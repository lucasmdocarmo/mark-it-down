import AppKit

/// The headings of the shown document, as a section of the sidebar. It knows neither the page nor the file.
@MainActor final class OutlineView: NSView {
    /// The owner wants to go to this line, counted from 0.
    var onChoose: ((_ line: Int) -> Void)?
    /// The keyboard should go back to the page.
    var onEscape: (() -> Void)?
    /// The owner has opened or collapsed the section.
    var onCollapse: ((_ isCollapsed: Bool) -> Void)?
    /// `fittingHeight` has changed.
    var onResize: (() -> Void)?

    let header = NSButton()
    let table = HeadingTable()
    private let scroll = NSScrollView()
    private static let headerHeight: CGFloat = 30, rowHeight: CGFloat = 26

    var isCollapsed = false {
        didSet {
            guard isCollapsed != oldValue else { return }
            if isCollapsed, window?.firstResponder === table { onEscape?() }
            showParts()
            onResize?()
        }
    }

    /// The height at which every heading shows. With less the list scrolls. A document without headings needs none.
    var fittingHeight: CGFloat {
        if headings.isEmpty { return 0 }
        return Self.headerHeight + (isCollapsed ? 0 : CGFloat(headings.count) * Self.rowHeight + 6)
    }

    /// The one the owner went to, and the line at the top once the page was there. The last headings of a document
    /// can't get to the top, and would never be marked otherwise.
    private var chosen: (index: Int, topLine: Int?)?

    /// In the order of their lines.
    var headings: [Heading] = [] {
        didSet {
            guard headings != oldValue else { return }
            chosen = nil
            topLevel = headings.map(\.level).min() ?? 1
            current = headingBeingRead
            let place = scroll.contentView.bounds.origin, selected = table.selectedRow
            table.reloadData()
            if headings.indices.contains(selected) { table.selectRowIndexes([selected], byExtendingSelection: false) }
            table.scroll(place)
            showParts()
            if headings.count != oldValue.count { onResize?() }
        }
    }

    /// The line at the top of the page, counted from 0.
    var topLine = 0 {
        didSet {
            if let chosen, chosen.topLine != topLine {
                self.chosen = chosen.topLine == nil ? (chosen.index, topLine) : nil
            }
            mark(headingBeingRead)
        }
    }

    /// For a TeX project: the row to mark, that of the section the cursor is in, and not what the top line says.
    var cursorRow: Int??
    /// The row that `onChoose` is about: a project has the same line in many files.
    private(set) var chosenRow = 0

    /// After `cursorRow` is another.
    func markCursor() { mark(headingBeingRead) }

    private var topLevel = 1
    /// The heading of the part being read. Nil before the first.
    private(set) var current: Int?

    init() {
        super.init(frame: .zero)
        scroll.setUp(around: table, label: "Outline")
        table.rowHeight = Self.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.onReturn = { [unowned self] in choose(table.selectedRow) }
        table.onEscape = { [unowned self] in onEscape?() }
        header.attributedTitle = .line("OUTLINE", font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor)
        header.isBordered = false
        header.alignment = .left
        header.imagePosition = .imageTrailing
        header.imageHugsTitle = true
        header.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        header.contentTintColor = .secondaryLabelColor
        header.setAccessibilityLabel("Outline")
        header.target = self
        header.action = #selector(toggle)
        [header, scroll].forEach(addSubview)
        showParts()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        header.frame = NSRect(x: 16, y: 0, width: max(size.width - 28, 0), height: Self.headerHeight)
        scroll.frame = NSRect(x: 0, y: Self.headerHeight, width: size.width, height: max(size.height - Self.headerHeight, 0))
    }

    /// The line between it and what is above.
    override func draw(_ dirtyRect: NSRect) {
        guard !headings.isEmpty else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: hairline).fill()
    }

    private func showParts() {
        header.isHidden = headings.isEmpty
        header.image = NSImage(systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        header.setAccessibilityExpanded(!isCollapsed)
        scroll.isHidden = headings.isEmpty || isCollapsed
        needsDisplay = true
    }

    @objc private func toggle() {
        isCollapsed.toggle()
        onCollapse?(isCollapsed)
    }

    private var headingBeingRead: Int? {
        if let cursorRow { return cursorRow.flatMap { headings.indices.contains($0) ? $0 : nil } }
        return chosen?.index ?? headings.lastIndex { $0.line <= topLine }
    }

    private func mark(_ index: Int?) {
        guard index != current else { return }
        let old = current
        current = index
        for row in [old, index].compactMap({ $0 }) {
            (table.rowView(atRow: row, makeIfNecessary: false) as? TreeRowView).map { show($0, row) }
        }
        // Not away from what the owner is looking at.
        if let index, table.window?.firstResponder !== table { table.scrollRowToVisible(index) }
    }

    private func show(_ view: TreeRowView, _ row: Int) {
        view.isActive = row == current
        view.setAccessibilityLabel(view.isActive ? "Being read" : nil)
    }

    @objc private func clicked() { choose(table.clickedRow) }

    /// Not private: the self-test chooses a row this way.
    func choose(_ row: Int) {
        guard headings.indices.contains(row) else { return }
        chosen = (row, nil)
        chosenRow = row
        mark(row)
        onChoose?(headings[row].line)
    }
}

extension OutlineView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in table: NSTableView) -> Int { headings.count }

    func tableView(_ table: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = TreeRowView()
        show(view, row)
        return view
    }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let heading = headings[row]
        let view = table.makeView(withIdentifier: HeadingView.identifier, owner: nil) as? HeadingView ?? HeadingView()
        view.show(heading, depth: heading.level - topLevel)
        return view
    }
}

@MainActor final class HeadingTable: NSTableView {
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
}

@MainActor private final class HeadingView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("heading")
    private let label = NSTextField(labelWithString: "")
    private var depth = 0

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ heading: Heading, depth: Int) {
        self.depth = depth
        let text = heading.text.onOneLine
        label.stringValue = text.isEmpty ? "Untitled" : text
        label.font = .systemFont(ofSize: 13, weight: depth == 0 ? .medium : .regular)
        toolTip = label.stringValue
        label.setAccessibilityLabel("\(label.stringValue), level \(heading.level)")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 14 + CGFloat(depth) * 14, y: (bounds.height - height) / 2, height: height, to: bounds.width - 12)
    }
}
