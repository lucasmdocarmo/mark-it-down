import AppKit
import MarkITDownCore

/// Opens a file of the shown folder by a part of its name. Part of the window, so it never leaves it.
@MainActor final class OpenByNamePanel: NSView {
    typealias Finder = @Sendable (String) async -> [URL]

    /// The file stays open. Only for one that is there.
    var onOpen: ((_ file: FileID, _ inNewWindow: Bool) -> Void)?
    /// The panel should go away, with or without a choice.
    var onClose: (() -> Void)?
    /// `fittingSize` has changed.
    var onResize: (() -> Void)?

    let field = PlainSearchField()
    let table = NSTableView()
    private let scroll = NSScrollView()
    private let root: URL
    private let find: Finder
    private let refresh: @Sendable () async -> Void

    private(set) var files: [URL] = []
    /// Chosen, but no longer there.
    private(set) var gone: Set<URL> = []
    private var message: String?
    private var isReading = false
    private var reading: Task<Void, Never>?
    /// Go up with every query, and whenever the panel opens or closes: what an earlier one brings is too late.
    private var queries = 0, openings = 0
    /// The query the list is for.
    private var listed = 0
    private var isChoosing = false
    /// Return was pressed before the list was the one for what was typed: whether for a new window.
    private var early: Bool?

    static let rowHeight: CGFloat = 28
    private static let shownRows = 10, fieldHeight: CGFloat = 40

    convenience init(folder: URL, search: NameSearch) {
        self.init(folder: folder, find: { await search.find($0) }, refresh: { await search.refresh() })
    }

    init(folder: URL, find: @escaping Finder, refresh: @escaping @Sendable () async -> Void) {
        root = folder
        self.find = find
        self.refresh = refresh
        super.init(frame: .zero)
        field.setUp(label: "Open a file by name", delegate: self)
        scroll.setUp(around: table, label: "Files found")
        table.refusesFirstResponder = true
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        [field, scroll].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Open by name")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// ⌘P. Call it once the panel is in the window.
    func start() {
        openings += 1
        isChoosing = false
        early = nil
        gone = []
        field.stringValue = ""
        show([], message: nil)
        window?.makeFirstResponder(field)

        // The folder may have changed since. Until it is read, the last list has to do.
        let opening = openings
        isReading = true
        reading?.cancel()
        reading = Task { [weak self, refresh] in
            await refresh()
            guard let self, openings == opening else { return }
            isReading = false
            look(keepingHighlight: true)
        }
    }

    func close() {
        openings += 1
        queries += 1
        reading?.cancel()
        onClose?()
    }

    private func look(keepingHighlight: Bool = false) {
        queries += 1
        let query = queries, text = field.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            listed = query
            return show([], message: nil)
        }
        Task { [weak self, find] in
            let found = await find(text)
            guard let self, queries == query else { return }
            show(found, message: isReading ? "Reading the folder…" : "No file matches", keepingHighlight: keepingHighlight)
            listed = query
            if let inNewWindow = early { choose(inNewWindow: inNewWindow) }
        }
    }

    private func show(_ found: [URL], message: String?, keepingHighlight: Bool = false) {
        let before = keepingHighlight ? highlighted : nil
        files = found
        self.message = found.isEmpty ? message : nil
        table.reloadData()
        let row = before.flatMap(files.firstIndex) ?? 0
        if files.isEmpty { table.deselectAll(nil) } else { highlight(row) }
        onResize?()
    }

    // MARK: Choosing

    var highlighted: URL? { files.indices.contains(table.selectedRow) ? files[table.selectedRow] : nil }

    private func highlight(_ row: Int) {
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func move(_ step: Int) {
        guard !files.isEmpty else { return }
        highlight((max(table.selectedRow, 0) + step + files.count) % files.count)
        // The keyboard stays in the field, so VoiceOver has to be told where to look.
        if let row = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true) {
            NSAccessibility.post(element: row, notification: .focusedUIElementChanged)
        }
    }

    private func choose(inNewWindow: Bool) {
        guard listed == queries else { return early = inNewWindow }
        early = nil
        guard let url = highlighted, !isChoosing else { return }
        isChoosing = true
        let opening = openings
        Task { [weak self] in
            // The disk may be slow, so it is asked elsewhere.
            let file = await Task.detached { Self.isFile(url) ? FileID(url) : nil }.value
            guard let self, openings == opening else { return }
            isChoosing = false
            guard let file else {
                gone.insert(url)
                if let row = files.firstIndex(of: url) { table.reloadData(forRowIndexes: [row], columnIndexes: [0]) }
                return NSSound.beep()
            }
            close()
            onOpen?(file, inNewWindow)
        }
    }

    private nonisolated static func isFile(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    @objc private func clicked() {
        guard files.indices.contains(table.clickedRow) else { return }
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

    // MARK: Looks

    /// Give it `NSRect(panel: panel.fittingSize, in: …)` as its frame.
    override var fittingSize: NSSize {
        let rows = message == nil ? min(files.count, Self.shownRows) : 1
        return NSSize(width: 480, height: Self.fieldHeight + (rows > 0 ? CGFloat(rows) * Self.rowHeight + 4 : 0))
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        field.frame = NSRect(x: 8, y: 8, width: max(size.width - 16, 0), height: 24)
        scroll.frame = NSRect(x: 1, y: Self.fieldHeight, width: max(size.width - 2, 0),
                              height: max(size.height - Self.fieldHeight - 4, 0))
    }

    override func draw(_ dirtyRect: NSRect) { drawMenuCard() }

    /// The folders between the open one and the file, or all of them if it lies elsewhere.
    private func folder(of url: URL) -> String {
        let own = url.deletingLastPathComponent().pathComponents, open = root.pathComponents
        return own.starts(with: open) ? own.dropFirst(open.count).joined(separator: "/") : url.deletingLastPathComponent().path
    }
}

extension OpenByNamePanel: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        early = nil
        look()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): move(1)
        case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): move(-1)
        case #selector(NSResponder.insertNewline): choose(inNewWindow: false)
        case #selector(NSResponder.cancelOperation): close()
        default: return false
        }
        return true
    }
}

extension OpenByNamePanel: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in table: NSTableView) -> Int { message == nil ? files.count : 1 }

    func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { message == nil }

    func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = MenuRowView()
        view.onHover = { [unowned self, unowned view] in
            let row = table.row(for: view)
            if files.indices.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        }
        return view
    }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        if let message { return MenuTextView(message, size: 13) }
        let url = files[row]
        return FoundFileView(url, folder: folder(of: url), query: field.stringValue, isGone: gone.contains(url))
    }
}

@MainActor final class FoundFileView: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: ""), folder = NSTextField(labelWithString: "")

    init(_ url: URL, folder path: String, query: String, isGone: Bool) {
        super.init(frame: .zero)
        let title = url.lastPathComponent.onOneLine, path = path.onOneLine
        let marks = NameMatch.marks(query, name: title, folder: path)
        icon.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        icon.contentTintColor = isGone ? .tertiaryLabelColor : .secondaryLabelColor
        let nameText = Self.marked(title, marks.name, size: 13, isGone ? .tertiaryLabelColor : .labelColor)
        let folderText = isGone
            ? .line("no longer there", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
            : Self.marked(path, marks.folder, size: 11, .secondaryLabelColor)
        for (label, size) in [(name, 13), (folder, 11)] as [(NSTextField, CGFloat)] {
            // Where the line stands goes by this, not by the fonts of the text.
            label.font = .systemFont(ofSize: size)
            label.maximumNumberOfLines = 1
            label.cell?.usesSingleLineMode = true
            label.cell?.lineBreakMode = .byTruncatingMiddle
        }
        name.attributedStringValue = nameText
        folder.attributedStringValue = folderText
        [icon, name, folder].forEach(addSubview)
        textField = name
        toolTip = url.path
        setAccessibilityLabel([title, path, isGone ? "no longer there" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private static func marked(_ text: String, _ marks: Set<Int>, size: CGFloat, _ color: NSColor) -> NSAttributedString {
        let line = NSMutableAttributedString(attributedString: .line(text, font: .systemFont(ofSize: size), color: color))
        for (offset, index) in text.indices.enumerated() where marks.contains(offset) {
            line.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.controlAccentColor],
                               range: NSRange(index..<text.index(after: index), in: text))
        }
        return line
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 11, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let end = bounds.width - 11, height = ceil(name.intrinsicContentSize.height)
        // The name goes first; the folder has what is left, but always enough to tell something.
        let forFolder = folder.stringValue.isEmpty ? 0 : min(folder.textWidth + 6, 90)
        name.frame = NSRect(x: 34, y: (bounds.height - height) / 2, height: height, to: min(34 + name.textWidth, end - forFolder))
        let small = ceil(folder.intrinsicContentSize.height)
        folder.frame = NSRect(x: name.frame.maxX + 6, y: (bounds.height - small) / 2, height: small, to: end)
    }
}
