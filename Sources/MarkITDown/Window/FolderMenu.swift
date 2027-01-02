import AppKit
import MarkITDownCore

/// What the folder menu lists.
struct FolderList: Equatable {
    var current: FileID
    var favorites: [FileID] = []
    /// The latest first. Saved folders among them are listed once, as saved.
    var recents: [FileID] = []
    var unsaved: Set<FileID> = []
    /// What the owner called some of `favorites`.
    var names: [FileID: String] = [:]

    struct Entry: Equatable {
        let folder: FileID
        let name: String
        /// As much of the path as tells it from another folder of the same name.
        let parent: String?
        let isFavorite: Bool

        /// For a line of a menu, which has no second column.
        var title: String { parent.map { "\(name) — \($0)" } ?? name }
    }

    var entries: [Entry] {
        var seen: Set<FileID> = []
        let folders = (favorites.map { ($0, true) } + recents.map { ($0, false) }).filter { seen.insert($0.0).inserted }
        let parts = folders.map { $0.0.url.pathComponents }
        let titles = zip(folders, parts).map { names[$0.0] ?? $1.last ?? $0.0.path }
        let sameName = Dictionary(grouping: zip(titles, parts), by: \.0)
        return folders.indices.map { index in
            let folder = folders[index], own = parts[index], title = titles[index]
            let others = (sameName[title] ?? []).map(\.1).filter { $0 != own }
            var parent: String?
            if !others.isEmpty, own.count > 1 {
                let length = (2...max(own.count, 2)).first { count in
                    !others.contains { $0.suffix(count) == own.suffix(count) }
                } ?? own.count
                // Its own last part is left out, unless a given name hides it.
                parent = own.suffix(length).dropLast(names[folder.0] == nil ? 1 : 0).joined(separator: "/")
                    .replacing(/^\/\//, with: "/")
            }
            return Entry(folder: folder.0, name: title, parent: parent, isFavorite: folder.1)
        }
    }

    /// Accents and letter case don't count.
    static func matches(_ entry: Entry, _ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        // A given name doesn't make the folder's own one forgotten.
        return query.isEmpty || [entry.name, entry.parent ?? "", entry.folder.url.lastPathComponent].contains {
            $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

@MainActor protocol FolderMenuDelegate: AnyObject {
    func folderMenu(_ menu: FolderMenu, choose folder: FileID, inNewWindow: Bool)
    func folderMenu(_ menu: FolderMenu, setFavorite folder: FileID, _ isFavorite: Bool)
    /// Of a folder that no longer exists: from the saved folders and the recent ones.
    func folderMenu(_ menu: FolderMenu, forget folder: FileID)
    /// Of saved folders only.
    func folderMenu(_ menu: FolderMenu, rename folder: FileID)
    /// A saved folder that is gone: the owner shows where it is now.
    func folderMenu(_ menu: FolderMenu, locate folder: FileID)
    func folderMenuOpenFolder(_ menu: FolderMenu, inNewWindow: Bool)
}

/// Switches folders. Part of the window, so it never leaves it.
@MainActor final class FolderMenu: NSView {
    static let rowHeight: CGFloat = 28
    private static let headingHeight: CGFloat = 22
    private static let shownRows = 10

    private enum Line {
        case heading(String)
        case folder(FolderList.Entry)
        case nothing
    }

    weak var delegate: FolderMenuDelegate?
    /// Called whenever the menu should go away, chosen or not.
    var onClose: (() -> Void)?
    /// Called when the height that fits the list has changed.
    var onResize: (() -> Void)?

    let field = NSSearchField()
    let table = NSTableView()
    let openFolder = MenuFooter()
    private let scroll = NSScrollView()
    private let exists: @Sendable (FileID) -> Bool
    private var lines: [Line] = []
    private(set) var missing: Set<FileID> = []
    private var opened = 0
    /// Since the menu opened or the filter changed.
    private var ownerMovedHighlight = false

    var list: FolderList {
        didSet { if list != oldValue { reload(keepingHighlight: true) } }
    }

    init(list: FolderList, exists: @escaping @Sendable (FileID) -> Bool = FolderMenu.isFolder) {
        self.list = list
        self.exists = exists
        super.init(frame: .zero)

        field.placeholderString = "Filter folders"
        field.setAccessibilityLabel("Filter folders")
        field.delegate = self
        field.focusRingType = .none

        let column = NSTableColumn()
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.refusesFirstResponder = true
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Folders")
        // Filled for the row under the pointer as it opens.
        table.menu = NSMenu()
        table.menu?.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        openFolder.onClick = { [unowned self] in choose(openFolderInNewWindow: $0) }
        openFolder.onHover = { [unowned self] in point(at: nil) }
        [field, scroll, openFolder].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Switch folder")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// Call it when the menu is shown.
    func start() {
        opened += 1
        missing = []
        field.stringValue = ""
        reload(keepingHighlight: false)
        window?.makeFirstResponder(field)

        // A folder on a disk that no longer answers must not hold up the others, nor the window.
        let number = opened, exists = exists, queue = OperationQueue()
        queue.maxConcurrentOperationCount = 8
        queue.qualityOfService = .userInitiated
        for entry in list.entries {
            queue.addOperation { [weak self] in
                guard !exists(entry.folder) else { return }
                DispatchQueue.main.async {
                    guard let self, self.opened == number else { return }
                    self.missing.insert(entry.folder)
                    self.reload(keepingHighlight: true)
                }
            }
        }
    }

    nonisolated static func isFolder(_ folder: FileID) -> Bool {
        var info = stat()
        return stat(folder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    // MARK: Lines

    private func reload(keepingHighlight: Bool) {
        let before = highlighted
        if !keepingHighlight { ownerMovedHighlight = false }
        let found = list.entries.filter { FolderList.matches($0, field.stringValue) }
        lines = []
        for (title, isFavorite) in [("Saved Folders", true), ("Recent", false)] {
            let section = found.filter { $0.isFavorite == isFavorite }
            if !section.isEmpty { lines += [.heading(title)] + section.map(Line.folder) }
        }
        if lines.isEmpty { lines = [.nothing] }
        let place = scroll.contentView.bounds.origin
        table.reloadData()

        let folders = lines.indices.compactMap { index in entry(at: index).map { (index, $0.folder) } }
        // One key flips to another folder: the shown one is not what the owner is after.
        let next = folders.first { $0.1 != list.current && !missing.contains($0.1) } ?? folders.first
        // The footer stays highlighted only when the owner went there.
        let same = keepingHighlight ? folders.first { $0.1 == before && (ownerMovedHighlight || !missing.contains($0.1)) } : nil
        if keepingHighlight, before == nil, openFolder.isHighlighted, !found.isEmpty {
            highlight(nil)
        } else {
            highlight((same ?? next)?.0)
        }
        if keepingHighlight { table.scroll(place) }
        onResize?()
    }

    private func entry(at index: Int) -> FolderList.Entry? {
        guard lines.indices.contains(index), case .folder(let entry) = lines[index] else { return nil }
        return entry
    }

    /// Nil when it is Open Folder….
    var highlighted: FileID? { entry(at: table.selectedRow)?.folder }

    /// Names of the folders that are listed, in order.
    var shownFolders: [FileID] { lines.indices.compactMap { entry(at: $0)?.folder } }

    private func highlight(_ index: Int?) {
        openFolder.isHighlighted = index == nil
        if let index {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    private func point(at index: Int?) {
        ownerMovedHighlight = true
        highlight(index)
    }

    private func move(_ step: Int) {
        let stops: [Int?] = lines.indices.filter { entry(at: $0) != nil } + [nil]
        let now = stops.firstIndex(of: openFolder.isHighlighted ? nil : table.selectedRow) ?? 0
        let next = stops[(now + step + stops.count) % stops.count]
        point(at: next)
        // The first folder brings its heading along.
        if let next { table.scrollRowToVisible(next == 1 ? 0 : next); table.scrollRowToVisible(next) }
    }

    // MARK: Choosing

    private func choose(inNewWindow: Bool) {
        guard let folder = highlighted else { return choose(openFolderInNewWindow: inNewWindow) }
        guard !missing.contains(folder) else {
            guard entry(at: table.selectedRow)?.isFavorite == true else { return NSSound.beep() }
            onClose?()
            delegate?.folderMenu(self, locate: folder)
            return
        }
        onClose?()
        delegate?.folderMenu(self, choose: folder, inNewWindow: inNewWindow)
    }

    private func choose(openFolderInNewWindow inNewWindow: Bool) {
        onClose?()
        delegate?.folderMenuOpenFolder(self, inNewWindow: inNewWindow)
    }

    @objc private func clicked() {
        guard entry(at: table.clickedRow) != nil else {
            // A click between the folders may have taken the highlight away.
            if highlighted == nil { highlight(nil) }
            return
        }
        highlight(table.clickedRow)
        choose(inNewWindow: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
    }

    /// ⌘-Return never reaches the field as a command.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers == .command, [36, 76].contains(event.keyCode) else {
            return super.performKeyEquivalent(with: event)
        }
        choose(inNewWindow: true)
        return true
    }

    // MARK: Right click

    /// What a right click on the row of this folder offers. Only a saved folder has something.
    func commands(for folder: FileID) -> [NSMenuItem] {
        guard list.entries.contains(where: { $0.folder == folder && $0.isFavorite }) else { return [] }
        var commands = [("Rename…", #selector(rename)), ("Remove from Saved Folders", #selector(unsave))]
        if missing.contains(folder) { commands.append(("Locate…", #selector(locate))) }
        return commands.map { title, action in
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = folder
            return item
        }
    }

    @objc private func rename(_ item: NSMenuItem) {
        if let folder = item.representedObject as? FileID { delegate?.folderMenu(self, rename: folder) }
    }

    @objc private func unsave(_ item: NSMenuItem) {
        if let folder = item.representedObject as? FileID { delegate?.folderMenu(self, setFavorite: folder, false) }
    }

    @objc private func locate(_ item: NSMenuItem) {
        guard let folder = item.representedObject as? FileID else { return }
        onClose?()
        delegate?.folderMenu(self, locate: folder)
    }

    // MARK: Looks

    /// Room for everything, or for ten folders.
    var fittingHeight: CGFloat {
        var folders = 0, height: CGFloat = 0
        for index in lines.indices {
            if entry(at: index) != nil { folders += 1 }
            if folders > Self.shownRows { break }
            height += self.height(of: index)
        }
        return height + 40 + Self.footerHeight + 4
    }

    private static let footerHeight: CGFloat = 38

    private func height(of index: Int) -> CGFloat {
        if case .heading = lines[index] { Self.headingHeight } else { Self.rowHeight }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        field.frame = NSRect(x: 8, y: 8, width: max(size.width - 16, 0), height: 24)
        scroll.frame = NSRect(x: 1, y: 40, width: max(size.width - 2, 0),
                              height: max(size.height - 40 - Self.footerHeight - 4, 0))
        openFolder.frame = NSRect(x: 1, y: size.height - 33, width: max(size.width - 2, 0), height: Self.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: 8, yRadius: 8)
        shape.lineWidth = hairline
        NSColor.panel.setFill()
        shape.fill()
        NSColor.tertiaryLabelColor.setStroke()
        shape.stroke()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - Self.footerHeight, width: bounds.width, height: hairline).fill()
    }
}

extension FolderMenu: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = entry(at: table.clickedRow).map { commands(for: $0.folder) } ?? []
    }
}

extension FolderMenu: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        reload(keepingHighlight: false)
        table.scrollRowToVisible(0)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): move(1)
        case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): move(-1)
        case #selector(NSResponder.insertNewline): choose(inNewWindow: false)
        case #selector(NSResponder.cancelOperation): onClose?()
        default: return false
        }
        return true
    }
}

extension FolderMenu: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in table: NSTableView) -> Int { lines.count }

    func tableView(_ table: NSTableView, heightOfRow row: Int) -> CGFloat { height(of: row) }

    func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { entry(at: row) != nil }

    func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = MenuRowView()
        view.onHover = { [unowned self, unowned view] in
            let row = table.row(for: view)
            if entry(at: row) != nil { point(at: row) }
        }
        return view
    }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        switch lines[row] {
        case .heading(let title): return MenuTextView(title, size: 11)
        case .nothing: return MenuTextView("No folder matches", size: 13)
        case .folder(let entry):
            let isMissing = missing.contains(entry.folder)
            let cell = FolderCellView(entry, isCurrent: entry.folder == list.current,
                                      isUnsaved: list.unsaved.contains(entry.folder), isMissing: isMissing)
            cell.onButton = { [unowned self] in
                if isMissing {
                    delegate?.folderMenu(self, forget: entry.folder)
                } else {
                    delegate?.folderMenu(self, setFavorite: entry.folder, !entry.isFavorite)
                }
            }
            return cell
        }
    }
}

/// Follows the pointer, as the rows of a menu do.
@MainActor final class MenuRowView: NSTableRowView {
    var onHover: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInActiveApp], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onHover?() }

    override var isEmphasized: Bool { get { false } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        fillRounded(bounds.insetBy(dx: 4, dy: 1), .unemphasizedSelectedContentBackgroundColor)
    }
}

@MainActor final class MenuTextView: NSTableCellView {
    init(_ text: String, size: CGFloat) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size)
        label.textColor = .secondaryLabelColor
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: 11, y: size > 11 ? 6 : 3))
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

@MainActor final class FolderCellView: NSTableCellView {
    let button = NSButton()
    var onButton: (() -> Void)?
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let parent = NSTextField(labelWithString: "")
    private let dot = NSTextField(labelWithString: "•")

    init(_ entry: FolderList.Entry, isCurrent: Bool, isUnsaved: Bool, isMissing: Bool) {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        icon.contentTintColor = isMissing ? .tertiaryLabelColor : .secondaryLabelColor
        name.stringValue = entry.name
        name.font = .systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
        name.textColor = isMissing ? .tertiaryLabelColor : .labelColor
        parent.stringValue = entry.parent ?? ""
        parent.font = .systemFont(ofSize: 11)
        parent.textColor = isMissing ? .tertiaryLabelColor : .secondaryLabelColor
        for label in [name, parent] {
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
        }
        dot.font = .systemFont(ofSize: 15, weight: .bold)
        dot.isHidden = !isUnsaved
        dot.setAccessibilityLabel("Has unsaved files")

        let (symbol, label) = isMissing ? ("xmark", "Remove \(entry.name) from the list")
            : entry.isFavorite ? ("star.fill", "Remove from Saved Folders")
            : ("star", "Save Folder")
        // VoiceOver gets to the button by itself, so what it hears names the folder.
        let spoken = isMissing ? label
            : entry.isFavorite ? "Remove \(entry.name) from Saved Folders" : "Save Folder \(entry.name)"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: spoken)
        button.toolTip = label
        button.setAccessibilityLabel(spoken)
        button.isBordered = false
        button.contentTintColor = entry.isFavorite && !isMissing ? .controlAccentColor : .secondaryLabelColor
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(pressed)

        toolTip = entry.folder.path + (isMissing ? "\nThis folder no longer exists." : "")
        [icon, name, parent, dot, button].forEach(addSubview)
        textField = name
        setAccessibilityLabel(([entry.name, entry.parent] + [
            isCurrent ? "shown now" : nil, isUnsaved ? "has unsaved files" : nil, isMissing ? "no longer exists" : nil,
        ]).compactMap { $0 }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func pressed() { onButton?() }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 11, y: (bounds.height - 16) / 2, width: 16, height: 16)
        button.frame = NSRect(x: bounds.width - 32, y: (bounds.height - 22) / 2, width: 22, height: 22)
        var end = button.frame.minX - 4
        if !dot.isHidden {
            let size = dot.intrinsicContentSize
            dot.frame = NSRect(x: end - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            end -= size.width + 2
        }
        // The name goes first; the parent has what is left, but always enough to tell something.
        let height = ceil(name.intrinsicContentSize.height), wanted = name.textWidth
        let forParent = parent.stringValue.isEmpty ? 0 : min(parent.textWidth + 6, 90)
        name.frame = NSRect(x: 34, y: (bounds.height - height) / 2, height: height, to: min(34 + wanted, end - forParent))
        parent.frame = NSRect(x: name.frame.maxX + 6, y: (bounds.height - 14) / 2, height: 14, to: end)
    }
}

/// Open Folder…, always in reach below the list.
@MainActor final class MenuFooter: NSView {
    var onClick: ((_ inNewWindow: Bool) -> Void)?
    var onHover: (() -> Void)?
    private let button = NSButton()

    var isHighlighted = false {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
        button.title = "Open Folder…"
        button.isBordered = false
        button.alignment = .left
        button.font = .systemFont(ofSize: 13)
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(pressed)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func performClick() { button.performClick(nil) }

    @objc private func pressed() { onClick?(NSApp.currentEvent?.modifierFlags.contains(.command) == true) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        button.frame = NSRect(x: 12, y: 0, width: max(size.width - 24, 0), height: size.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInActiveApp], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onHover?() }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted { fillRounded(bounds.insetBy(dx: 4, dy: 1), .unemphasizedSelectedContentBackgroundColor) }
    }
}
