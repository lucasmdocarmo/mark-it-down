import AppKit
import MarkITDownCore

@MainActor protocol FolderTreeDelegate: AnyObject {
    /// `isText` is false for what only Show All Files lists; `permanent` is always true then.
    func folderTree(_ tree: FolderTreeView, open file: FileID, isText: Bool, permanent: Bool)
    /// Also sent when showing the active file opened a folder. Not sent for the folders given to `show`.
    func folderTree(_ tree: FolderTreeView, didSetExpanded folder: FileID, _ isExpanded: Bool)
    /// Nil is the shown folder itself.
    func folderTree(_ tree: FolderTreeView, newFileIn folder: FileID?)
    func folderTreeDidCancel(_ tree: FolderTreeView)
}

/// The files and folders below one folder. Each level is listed when it is opened, away from the main thread.
@MainActor final class FolderTreeView: NSView {
    typealias Lister = @Sendable (URL, ListingOptions) throws -> [FileNode]

    weak var delegate: FolderTreeDelegate?
    let outline = TreeOutlineView()
    let pinned = PinnedParents()
    private let scroll = NSScrollView()
    private let rootMessage = NSTextField(labelWithString: "")
    private let lister: Lister

    private var root: TreeRow?
    private var options = ListingOptions()
    /// Paths of the open folders, those inside closed ones and those that are gone for now included.
    private(set) var expanded: Set<String> = []
    /// The active file, until it was scrolled into view. A folder without it is listed again once.
    private var toReveal: (file: FileID, listedAgain: Bool)?
    /// Of the shown folder only, so that one that never answers can't hold up the next.
    private var queue = OperationQueue()

    init(lister: @escaping Lister = FolderLister.children) {
        self.lister = lister
        super.init(frame: .zero)

        let column = NSTableColumn()
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.rowHeight = 26
        outline.intercellSpacing = .zero
        outline.indentationPerLevel = 16
        outline.backgroundColor = .clear
        outline.focusRingType = .none
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.onReturn = { [unowned self] in open(row: outline.selectedRow, permanent: true) }
        outline.onEscape = { [unowned self] in delegate?.folderTreeDidCancel(self) }
        outline.setAccessibilityLabel("Files")
        let menu = NSMenu()
        let newFile = NSMenuItem(title: "New File…", action: #selector(makeFile), keyEquivalent: "")
        newFile.target = self
        menu.addItem(newFile)
        outline.menu = menu

        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        rootMessage.textColor = .secondaryLabelColor
        rootMessage.lineBreakMode = .byTruncatingMiddle
        pinned.isHidden = true
        pinned.scrollView = scroll
        pinned.onClick = { [unowned self] in showPinnedParent() }
        [scroll, rootMessage, pinned].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scroll.frame = bounds
        rootMessage.frame = NSRect(x: 14, y: 6, width: max(bounds.width - 28, 0), height: 18)
        pinned.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PinnedParents.height)
        updatePinned()
    }

    /// In the folder under the pointer, or beside the file there.
    @objc private func makeFile() {
        let row = outline.clickedRow < 0 ? nil : outline.item(atRow: outline.clickedRow) as? TreeRow
        delegate?.folderTree(self, newFileIn: row.flatMap { $0.isFolder ? $0 : $0.parent }?.id)
    }

    // MARK: What is shown

    /// Shows another folder. `expanded` holds the paths of the folders to open in it.
    func show(_ folder: FileID, options: ListingOptions = ListingOptions(), expanded: Set<String> = []) {
        self.options = options
        self.expanded = expanded
        toReveal = activeFile.map { ($0, false) }
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 8
        queue.qualityOfService = .userInitiated
        let url = folder.url
        let root = TreeRow(url: url, name: url.lastPathComponent, id: folder, isFolder: true, isText: false, parent: nil)
        self.root = root
        outline.reloadData()
        outline.scroll(.zero)
        updateMessage(of: root)
        list(root)
    }

    func setOptions(_ options: ListingOptions) {
        guard options != self.options else { return }
        self.options = options
        refresh()
    }

    /// Lists what is open again and keeps the place, the selection and the open folders.
    func refresh() {
        guard let root else { return }
        func listOpen(_ row: TreeRow) {
            list(row)
            for child in row.children ?? [] where child.isFolder && outline.isItemExpanded(child) { listOpen(child) }
        }
        listOpen(root)
    }

    /// Lists one folder again after a change on disk, wherever it is open.
    func refresh(_ folder: FileID) {
        guard let root else { return }
        func visit(_ row: TreeRow) {
            if row.id == folder { list(row) }
            for child in row.children ?? [] where child.isFolder && outline.isItemExpanded(child) { visit(child) }
        }
        visit(root)
    }

    /// Highlighted, scrolled into view, and its parents opened.
    var activeFile: FileID? {
        didSet {
            guard activeFile != oldValue else { return }
            outline.enumerateAvailableRowViews { view, row in
                (view as? TreeRowView)?.isActive = isActive(outline.item(atRow: row))
            }
            toReveal = activeFile.map { ($0, false) }
            reveal()
        }
    }

    private func isActive(_ item: Any?) -> Bool {
        guard let activeFile, let row = item as? TreeRow else { return false }
        return !row.isFolder && row.id == activeFile
    }

    // MARK: Listing

    private struct Listed: Sendable {
        let node: FileNode
        let id: FileID
    }

    private func list(_ row: TreeRow) {
        // One at a time for each folder, so that a disk that hangs is asked once.
        guard !row.isListing else {
            row.mustListAgain = true
            return
        }
        row.isListing = true
        row.mustListAgain = false
        let url = row.url, options = options, lister = lister
        queue.addOperation { [weak self] in
            // The IDs are found here because they ask the disk.
            let result = Result { try lister(url, options).map { Listed(node: $0, id: FileID($0.url)) } }
            DispatchQueue.main.async { self?.finish(row, options, result) }
        }
        guard row.children == nil else { return }
        Task { [weak self] in
            // Most folders are there at once, and a message for them would only flicker.
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, row.isListing, isShown(row) else { return }
            row.message = "Loading…"
            updateMessage(of: row)
        }
    }

    private func finish(_ row: TreeRow, _ asked: ListingOptions, _ result: Result<[Listed], Error>) {
        row.isListing = false
        guard isShown(row) else { return }
        guard asked == options else { return list(row) }
        switch result {
        case .success(let listed):
            row.message = !listed.isEmpty ? nil : options.allFiles ? "Empty" : "No text files"
            replaceChildren(of: row, with: listed)
        case .failure:
            row.message = "Can’t be opened"
            replaceChildren(of: row, with: [])
        }
        updateMessage(of: row)
        if row.mustListAgain { list(row) }
        reveal()
    }

    /// False once the row's folder, or one around it, is no longer listed.
    private func isShown(_ row: TreeRow) -> Bool {
        var row = row
        while !row.isGone, let parent = row.parent { row = parent }
        return row === root
    }

    private func replaceChildren(of row: TreeRow, with listed: [Listed]) {
        let old = row.children
        if let old, old.count == listed.count, zip(old, listed).allSatisfy({ $0.isSame($1.node, $1.id) }) { return }
        var kept = Dictionary((old ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        row.children = listed.map { item in
            if let same = kept[item.node.name], same.isSame(item.node, item.id) {
                kept[item.node.name] = nil
                return same
            }
            return TreeRow(url: item.node.url, name: item.node.name, id: item.id, isFolder: item.node.isFolder,
                           isText: item.node.isText, parent: row)
        }
        for gone in kept.values { gone.isGone = true }

        let selected = outline.item(atRow: outline.selectedRow) as? TreeRow
        let place = topRow()
        outline.reloadItem(row === root ? nil : row, reloadChildren: true)
        restoreExpanded(in: row)
        let selectedRow = selected.map { outline.row(forItem: $0) } ?? -1
        if selectedRow >= 0 {
            outline.selectRowIndexes([selectedRow], byExtendingSelection: false)
        } else {
            outline.deselectAll(nil)
        }
        if let place { restore(place) }
        updatePinned()
    }

    private func restoreExpanded(in row: TreeRow) {
        guard !expanded.isEmpty else { return }
        for child in row.children ?? [] where child.canOpen && expanded.contains(child.id.path) {
            if !outline.isItemExpanded(child) { outline.expandItem(child) }
        }
    }

    // MARK: Place

    /// The first visible rows, and how far each is from the top. Several, as the first may be about to go.
    private func topRow() -> [(row: TreeRow, distance: CGFloat)]? {
        let visible = outline.visibleRect
        guard visible.minY > 0 else { return nil }
        let rows = outline.rows(in: visible)
        return (rows.lowerBound..<rows.upperBound).compactMap { index in
            (outline.item(atRow: index) as? TreeRow).map { ($0, outline.rect(ofRow: index).minY - visible.minY) }
        }
    }

    private func restore(_ place: [(row: TreeRow, distance: CGFloat)]) {
        for (row, distance) in place {
            let index = outline.row(forItem: row)
            guard index >= 0 else { continue }
            outline.scroll(NSPoint(x: 0, y: max(outline.rect(ofRow: index).minY - distance, 0)))
            return
        }
    }

    private func reveal() {
        guard let (file, listedAgain) = toReveal, var row = root else { return }
        // Where the owner picked it, also when a link shows the same file elsewhere too.
        if let selected = outline.item(atRow: outline.selectedRow) as? TreeRow, isActive(selected) {
            toReveal = nil
            return outline.scrollRowToVisible(outline.selectedRow)
        }
        while true {
            // The listing that is on its way comes back here.
            guard let children = row.children else { return }
            if let found = children.first(where: { !$0.isFolder && $0.id == file }) {
                toReveal = nil
                let index = outline.row(forItem: found)
                outline.selectRowIndexes([index], byExtendingSelection: false)
                return outline.scrollRowToVisible(index)
            }
            let around = children.filter { $0.canOpen && $0.id.contains(file) }
            // A link to a folder is only the way when the folder itself is not.
            guard let next = around.first(where: { row.id.contains($0.id) }) ?? around.first else {
                if row.isListing { return }
                // It may be newer than the list, if it is in there at all.
                let mayBeNew = !listedAgain && row.id.contains(file)
                toReveal = mayBeNew ? (file, true) : nil
                if mayBeNew { list(row) }
                return
            }
            if !outline.isItemExpanded(next) { outline.expandItem(next) }
            row = next
        }
    }

    @objc private func scrolled() { updatePinned() }

    /// Names the open folders whose own rows are scrolled away above what can be seen.
    private func updatePinned() {
        let top = outline.visibleRect.minY
        func parents(atY y: CGFloat) -> [TreeRow] {
            var chain: [TreeRow] = []
            var row = (outline.item(atRow: outline.row(at: NSPoint(x: 1, y: y))) as? TreeRow)?.parent
            while let folder = row, folder !== root {
                chain.insert(folder, at: 0)
                row = folder.parent
            }
            return chain
        }
        func y(_ row: TreeRow) -> CGFloat { outline.rect(ofRow: outline.row(forItem: row)).minY }
        var folders: [TreeRow] = []
        if top > 0 {
            // The strip covers the first row, so the one below it counts, or else the strip would hide its parent.
            for candidate in [parents(atY: top + PinnedParents.height), parents(atY: top)]
            where folders.isEmpty && candidate.contains(where: { y($0) < top }) {
                folders = candidate.filter { y($0) < top + PinnedParents.height }
            }
        }
        pinned.folders = folders
        pinned.isHidden = folders.isEmpty
    }

    private func showPinnedParent() {
        guard let folder = pinned.folders.last else { return }
        let index = outline.row(forItem: folder)
        guard index >= 0 else { return }
        outline.scrollRowToVisible(index)
        outline.selectRowIndexes([index], byExtendingSelection: false)
    }

    // MARK: Actions

    /// What isn't text opens in another app, which a single click is too little for.
    @objc private func clicked() {
        guard let row = outline.item(atRow: outline.clickedRow) as? TreeRow, row.isFolder || row.isText else { return }
        open(row: outline.clickedRow, permanent: false)
    }

    /// The first click of the two already opened or closed a folder.
    @objc private func doubleClicked() {
        guard let row = outline.item(atRow: outline.clickedRow) as? TreeRow, !row.isFolder else { return }
        open(row: outline.clickedRow, permanent: true)
    }

    private func open(row index: Int, permanent: Bool) {
        guard index >= 0, let row = outline.item(atRow: index) as? TreeRow else { return }
        if !row.isFolder {
            delegate?.folderTree(self, open: row.id, isText: row.isText, permanent: permanent)
        } else if outline.isItemExpanded(row) {
            outline.collapseItem(row)
        } else if row.canOpen {
            outline.expandItem(row)
        }
    }

    private func updateMessage(of row: TreeRow) {
        if row === root {
            rootMessage.stringValue = row.message ?? ""
            rootMessage.isHidden = row.message == nil
        } else {
            let index = outline.row(forItem: row)
            guard index >= 0 else { return }
            (outline.view(atColumn: 0, row: index, makeIfNecessary: false) as? TreeCellView)?.show(row)
        }
    }
}

extension FolderTreeView: NSOutlineViewDataSource, NSOutlineViewDelegate {
    private func row(_ item: Any?) -> TreeRow? { item == nil ? root : item as? TreeRow }

    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { row(item)?.children?.count ?? 0 }

    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { row(item)!.children![index] }

    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { row(item)?.canOpen == true }

    /// A text file can be dragged onto the tabs.
    func outlineView(_ view: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let row = row(item), !row.isFolder, row.isText else { return nil }
        return TabPayload.file(window: nil, row.id).pasteboardItem
    }

    func outlineView(_ view: NSOutlineView, typeSelectStringFor column: NSTableColumn?, item: Any) -> String? {
        row(item)?.name
    }

    func outlineView(_ view: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let rowView = view.makeView(withIdentifier: id, owner: nil) as? TreeRowView ?? TreeRowView()
        rowView.identifier = id
        rowView.isActive = isActive(item)
        return rowView
    }

    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let row = row(item) else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = view.makeView(withIdentifier: id, owner: nil) as? TreeCellView ?? TreeCellView()
        cell.identifier = id
        cell.show(row)
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let row = notification.userInfo?["NSObject"] as? TreeRow else { return }
        if expanded.insert(row.id.path).inserted { delegate?.folderTree(self, didSetExpanded: row.id, true) }
        restoreExpanded(in: row)
        if !row.isListing { list(row) }
        updatePinned()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let row = notification.userInfo?["NSObject"] as? TreeRow else { return }
        // Or a listing that is still on its way would open it again.
        toReveal = nil
        if expanded.remove(row.id.path) != nil { delegate?.folderTree(self, didSetExpanded: row.id, false) }
        updatePinned()
    }
}

@MainActor final class TreeRow: NSObject {
    let url: URL
    let name: String
    let id: FileID
    let isFolder: Bool
    let isText: Bool
    private(set) weak var parent: TreeRow?
    /// Nil until listed.
    var children: [TreeRow]?
    var message: String?
    var isListing = false
    var mustListAgain = false
    var isGone = false

    init(url: URL, name: String, id: FileID, isFolder: Bool, isText: Bool, parent: TreeRow?) {
        self.url = url
        self.name = name
        self.id = id
        self.isFolder = isFolder
        self.isText = isText
        self.parent = parent
        super.init()
        if isFolder, leadsBack { message = "Same as above" }
    }

    /// A link to a folder this row is in. Opening it would go round in circles.
    private(set) lazy var leadsBack: Bool = {
        var folder = parent
        while let around = folder {
            if around.id == id { return true }
            folder = around.parent
        }
        return false
    }()

    var canOpen: Bool { isFolder && !leadsBack }

    func isSame(_ node: FileNode, _ id: FileID) -> Bool {
        name == node.name && isFolder == node.isFolder && isText == node.isText && self.id == id
    }
}

private extension FileID {
    /// Both paths are in the disk's own spelling, so the bytes tell.
    func contains(_ other: FileID) -> Bool {
        other.path.utf8.starts(with: (path == "/" ? path : path + "/").utf8)
    }
}

@MainActor final class TreeOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch event.keyCode {
        case 36 where modifiers.isEmpty, 76 where modifiers.isEmpty: onReturn?()
        case 53: onEscape?()
        default: super.keyDown(with: event)
        }
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        super.frameOfOutlineCell(atRow: row).offsetBy(dx: 6, dy: 0)
    }

    /// What can't be opened has its icon where a folder has its arrow.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        let shift: CGFloat = item(atRow: row).map(isExpandable) == true ? 6 : -14
        frame.origin.x += shift
        frame.size.width -= shift
        return frame
    }

    /// The strip with the parents' names covers the first row.
    override func scrollRowToVisible(_ row: Int) {
        super.scrollRowToVisible(row)
        guard row >= 0, row < numberOfRows else { return }
        let top = rect(ofRow: row).minY - PinnedParents.height
        if visibleRect.minY > max(top, 0) { scroll(NSPoint(x: 0, y: max(top, 0))) }
    }
}

/// Marks the active file quietly, and the selection only while the tree has the keyboard.
@MainActor final class TreeRowView: NSTableRowView {
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            needsDisplay = true
            setAccessibilityLabel(isActive ? "Active file" : nil)
        }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isActive { fillRounded(bounds.insetBy(dx: 6, dy: 1), .unemphasizedSelectedContentBackgroundColor) }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if isEmphasized { fillRounded(bounds.insetBy(dx: 6, dy: 1), .selectedContentBackgroundColor) }
    }
}

@MainActor func fillRounded(_ rect: NSRect, _ color: NSColor) {
    let shape = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
    color.setFill()
    shape.fill()
    // The fill alone is too faint for those who ask for more contrast.
    if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
        NSColor.labelColor.setStroke()
        shape.stroke()
    }
}

@MainActor private final class TreeCellView: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingMiddle
        name.maximumNumberOfLines = 1
        name.cell?.usesSingleLineMode = true
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        [icon, name, message].forEach(addSubview)
        textField = name
        imageView = icon
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ row: TreeRow) {
        name.stringValue = row.name
        icon.isHidden = row.canOpen
        icon.image = row.canOpen ? nil : TreeIcons.icon(for: row)
        message.stringValue = row.message ?? ""
        message.isHidden = row.message == nil
        toolTip = row.url.path
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let start: CGFloat = icon.isHidden ? 2 : 22
        let messageWidth = message.isHidden ? 0 : message.textWidth
        let end = bounds.width - 12
        icon.frame = NSRect(x: 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let height = ceil(name.intrinsicContentSize.height)
        name.frame = NSRect(x: start, y: (bounds.height - height) / 2, height: height,
                            to: end - (messageWidth > 0 ? messageWidth + 6 : 0))
        message.frame = NSRect(x: end - messageWidth, y: (bounds.height - 14) / 2, width: messageWidth, height: 14)
    }
}

extension NSRect {
    init(x: CGFloat, y: CGFloat, height: CGFloat, to end: CGFloat) {
        self.init(x: x, y: y, width: max(end - x, 0), height: height)
    }
}

@MainActor private enum TreeIcons {
    private static let markdown = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)
    private static let text = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
    private static let other = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)

    private static let folder = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)

    static func icon(for row: TreeRow) -> NSImage? {
        if row.isFolder { return folder }
        guard row.isText else { return other }
        return TextKind.kind(ofName: row.name) == .markdown ? markdown : text
    }
}

/// The names of the folders around the first visible row, on top of the tree.
@MainActor final class PinnedParents: NSView {
    static let height: CGFloat = 26

    var onClick: (() -> Void)?
    /// What the strip covers.
    weak var scrollView: NSScrollView?
    private let button = NSButton()

    init() {
        super.init(frame: .zero)
        button.isBordered = false
        button.alignment = .left
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.lineBreakMode = .byTruncatingMiddle
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(clicked)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var folders: [TreeRow] = [] {
        didSet {
            guard folders != oldValue else { return }
            let names = folders.map(\.name).joined(separator: " › ")
            button.title = names
            button.toolTip = folders.last?.url.path
            button.setAccessibilityLabel("Show folder \(names)")
        }
    }

    var title: String { button.title }

    func performClick() { button.performClick(nil) }

    @objc private func clicked() { onClick?() }

    override func scrollWheel(with event: NSEvent) { scrollView?.scrollWheel(with: event) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        button.frame = NSRect(x: 14, y: 0, width: max(size.width - 28, 0), height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.chrome.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: hairline).fill()
    }
}

extension NSTextField {
    /// Enough to show a label's text without cutting it.
    var textWidth: CGFloat { ceil(cell?.cellSize.width ?? 0) + 1 }
}
