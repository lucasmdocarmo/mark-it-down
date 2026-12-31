import AppKit
import MarkITDownCore

struct ListedFile {
    let file: FileID
    let name: String, folder: String
    let isChanged: Bool
    /// The pile's front file, or the active one in the list of all.
    let isFront: Bool
}

/// The files of a pile, or of the whole bar, hanging under its tab. It never takes the keyboard: the bar passes
/// the keys on, so the text keeps its cursor.
final class PileListPanel: NSPanel {
    static let maxRows = 10
    static let margin: CGFloat = 8

    private unowned let bar: TabBarView
    private let scroller = NSScrollView()
    private let column = FlippedView()
    private(set) var rows: [ListRow] = []
    private(set) var isKeyboardDriven = false
    private(set) var selected: Int?
    /// Where the pointer was when rows went away and the others moved up under it.
    private var pointerAtShrink: NSPoint?

    init(bar: TabBarView) {
        self.bar = bar
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none

        let card = Card(bar: bar)
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.scrollerStyle = .overlay
        scroller.verticalScrollElasticity = .none
        scroller.documentView = column
        card.addSubview(scroller)
        contentView = card
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// `anchor` is in the window's coordinates.
    func show(_ files: [ListedFile], canUnpile: Bool, under anchor: NSRect, of window: NSWindow) {
        let kept = selected.flatMap { rows.indices.contains($0) ? rows[$0].entry : nil }
        if files.count < column.subviews.count { pointerAtShrink = bar.pointer() }
        // A row that stays is the same view, or a press on it would lose its release.
        func row(_ entry: ListRow.Entry) -> ListRow { rows.first { $0.entry.isSame(as: entry) } ?? ListRow(in: bar) }
        let fileRows = files.enumerated().map { index, file in
            let row = row(.file(file))
            row.show(.file(file), number: index + 1, of: files.count)
            return row
        }
        if column.subviews != fileRows { column.subviews = fileRows }
        let unpile = canUnpile ? row(.unpile) : nil
        unpile?.show(.unpile, number: 0, of: 0)
        if let unpile, unpile.superview == nil { contentView?.addSubview(unpile) }
        rows = fileRows + [unpile].compactMap { $0 }

        let room = window.contentLayoutRect.union(window.contentView?.frame ?? .zero)
        let pad = Card.padding, height = ListRow.height, footer = canUnpile ? height + 2 * pad : 0
        let widest = rows.map(\.naturalWidth).max() ?? 0
        let width = min(max(widest + 2 * pad, 210), 380, room.width - 2 * Self.margin)
        // In a low window even ten rows can be too many.
        let fitting = Int((anchor.minY - room.minY - Self.margin - 2 * pad - footer) / height)
        let shown = CGFloat(max(1, min(files.count, Self.maxRows, fitting)))
        let size = NSSize(width: width, height: shown * height + 2 * pad + footer)
        let x = max(room.minX + Self.margin, min(anchor.minX, room.maxX - Self.margin - width))
        // One point up, so that the pointer meets no gap between the tab and its list.
        setFrame(window.convertToScreen(NSRect(origin: NSPoint(x: x, y: anchor.minY + 1 - size.height), size: size)), display: true)

        scroller.frame = NSRect(x: pad, y: pad, width: width - 2 * pad, height: shown * height)
        column.frame = NSRect(x: 0, y: 0, width: width - 2 * pad, height: CGFloat(files.count) * height)
        for (index, row) in fileRows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * height, width: column.frame.width, height: height)
        }
        unpile?.frame = NSRect(x: pad, y: size.height - pad - height, width: width - 2 * pad, height: height)
        (contentView as? Card)?.line = canUnpile ? size.height - footer : nil
        contentView?.needsDisplay = true

        guard let old = selected, !rows.isEmpty else { return }
        select(rows.firstIndex { $0.entry.isSame(as: kept) } ?? min(old, rows.count - 1), scrolls: true)
    }

    func fadeIn() {
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            animator().alphaValue = 1
        }
    }

    /// False right after the list has shrunk: a quick second click on ✕ would hit what has moved to its place.
    var hasPointerMoved: Bool {
        guard let pointerAtShrink else { return true }
        let now = bar.pointer()
        return hypot(now.x - pointerAtShrink.x, now.y - pointerAtShrink.y) > 4
    }

    // MARK: Selection

    func startKeyboard() {
        isKeyboardDriven = true
        select(rows.firstIndex(where: \.isFront) ?? 0, scrolls: true)
    }

    func moveSelection(by step: Int) {
        guard !rows.isEmpty else { return }
        select(((selected ?? 0) + step + rows.count) % rows.count, scrolls: true)
    }

    func pickSelection() {
        if let selected { rows[selected].pick() }
    }

    func select(_ row: ListRow) {
        select(rows.firstIndex { $0 === row }, scrolls: false)
    }

    private func select(_ index: Int?, scrolls: Bool) {
        selected = index
        for (i, row) in rows.enumerated() { row.isSelected = i == index }
        guard let index, scrolls else { return }
        rows[index].scrollToVisible(rows[index].bounds)
        // The focus stays in the text, so VoiceOver has to be told where to look.
        NSAccessibility.post(element: rows[index], notification: .focusedUIElementChanged)
    }
}

private final class Card: NSView {
    static let padding: CGFloat = 4
    var line: CGFloat?
    private unowned let bar: TabBarView

    init(bar: TabBarView) {
        self.bar = bar
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel("Files")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }

    override func mouseEntered(with event: NSEvent) { bar.pointerEnteredList() }
    override func mouseExited(with event: NSEvent) { bar.pointerLeftList() }

    override func draw(_ dirtyRect: NSRect) {
        let hairline = self.hairline
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: 8, yRadius: 8)
        NSColor.page.setFill()
        path.fill()
        bar.edgeColor.setStroke()
        path.lineWidth = hairline
        path.stroke()
        if let line {
            bar.edgeColor.setFill()
            NSRect(x: 0, y: line, width: bounds.width, height: hairline).fill()
        }
    }
}

final class ListRow: PressableView {
    enum Entry {
        case file(ListedFile), unpile

        func isSame(as other: Entry?) -> Bool {
            switch (self, other) {
            case (.file(let a), .file(let b)): a.file == b.file
            case (.unpile, .unpile): true
            default: false
            }
        }
    }

    static let height: CGFloat = 28
    private static let textStart: CGFloat = 30

    private(set) var entry = Entry.unpile
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    private unowned let bar: TabBarView

    init(in bar: TabBarView) {
        self.bar = bar
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    func show(_ entry: Entry, number: Int, of count: Int) {
        self.entry = entry
        needsDisplay = true
        if case .file(let listed) = entry {
            toolTip = listed.file.path
            let changed = listed.isChanged ? ", changed" : ""
            setAccessibilityLabel("\(listed.name), \(listed.folder), \(number) of \(count)\(changed)")
            setAccessibilitySelected(listed.isFront)
            setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Close") { [weak self] in
                self?.middleClicked()
                return true
            }])
        } else {
            setAccessibilityLabel("Unpile All")
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var isFront: Bool { if case .file(let listed) = entry { listed.isFront } else { false } }

    // The panel is never key, and a first click there must count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) { bar.list?.select(self) }

    func pick() {
        switch entry {
        case .file(let listed): bar.pick(listed.file)
        case .unpile: bar.unpileListed()
        }
    }

    override func clicked(from start: NSPoint, to end: NSPoint, count: Int) {
        guard case .file(let listed) = entry else {
            if bar.list?.hasPointerMoved == true { pick() }
            return
        }
        guard closeRect.contains(start) else { return pick() }
        if closeRect.contains(end) { bar.onAction(.close(listed.file)) }
    }

    override func middleClicked() {
        if case .file(let listed) = entry { bar.onAction(.close(listed.file)) }
    }

    override func canDrag(from point: NSPoint) -> Bool {
        if case .file = entry { !closeRect.contains(point) } else { false }
    }

    override func dragged(from event: NSEvent) {
        if case .file(let listed) = entry { bar.startDrag(.file(window: bar.windowID, listed.file), from: self, event: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        pick()
        return true
    }

    // MARK: Drawing

    private var closeRect: NSRect { NSRect(x: bounds.maxX - 22, y: bounds.midY - 8, width: 16, height: 16) }

    private var texts: (name: NSAttributedString, detail: NSAttributedString?) {
        switch entry {
        case .file(let listed):
            (.line(listed.name, font: .systemFont(ofSize: 13, weight: listed.isFront ? .medium : .regular), color: .labelColor),
             .line(listed.folder, font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
        case .unpile:
            (.line("Unpile All", font: .systemFont(ofSize: 13), color: .secondaryLabelColor), nil)
        }
    }

    /// Room for the dot is always there, so that typing in a file doesn't move anything.
    var naturalWidth: CGFloat {
        let (name, detail) = texts
        return Self.textStart + ceil(name.size().width) + (detail.map { ceil($0.size().width) + 5 } ?? 0) + 44
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected || isFront {
            let color = isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.18) : .quaternarySystemFill
            color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        var right = bounds.maxX - 8
        var symbol = "square.stack.3d.up.slash"
        if case .file(let listed) = entry {
            symbol = "doc.text"
            drawSymbol("xmark", in: closeRect, size: 9)
            if listed.isChanged { drawDot(at: NSPoint(x: closeRect.minX - 7, y: bounds.midY)) }
            right = closeRect.minX - 14
        }
        drawSymbol(symbol, in: NSRect(x: 8, y: 0, width: 16, height: bounds.height), size: 12)
        let (name, detail) = texts
        drawLine(name, detail: detail, in: NSRect(x: Self.textStart, y: 0, width: right - Self.textStart, height: bounds.height)) {
            // Here is where to look a file up, so the folder always shows. Past the list's widest it keeps 45 percent.
            let room = $2 - TabLayout.textGap, detail = min($1, max(room - $0, room * 0.45))
            return TabLayout.Texts(name: min($0, room - detail), detail: detail)
        }
    }
}
