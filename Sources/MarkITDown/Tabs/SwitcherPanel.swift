import AppKit
import MarkITDownCore

/// ⌃Tab: walks through the open files, the last used first, while ⌃ is held. Letting go opens the choice.
@MainActor final class Switcher {
    /// The open files, piled ones included, most recently used first. The first is the shown one.
    var files: () -> [ListedFile] = { [] }
    var onOpen: ((FileID) -> Void)?
    /// What the panel lies over, such as the window's content.
    weak var host: NSView?
    /// A quick ⌃Tab is over by then, and shows no panel.
    private let delay: TimeInterval

    private(set) var panel: SwitcherPanel?
    private var listed: [ListedFile] = []
    /// Nil while ⌃ is not held for this.
    private(set) var selected: Int?
    private var timer: Timer?
    private var observers: [any NSObjectProtocol] = []

    init(delay: TimeInterval = 0.15) {
        self.delay = delay
    }

    /// Give it every event of the window before anything else gets it. Returns true for one that ends here.
    func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 48, modifiers == .control || modifiers == [.control, .shift] {
                step(modifiers.contains(.shift) ? -1 : 1)
                return true
            }
            guard selected != nil else { return false }
            switch event.keyCode {
            case 53: cancel()
            case 36, 76: finish()
            case 125: step(1)
            case 126: step(-1)
            default: break
            }
            return true
        case .flagsChanged:
            if selected != nil, !event.modifierFlags.contains(.control) { finish() }
            return false
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard selected != nil else { return false }
            if let panel, panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)) { return false }
            cancel()
            return true
        default:
            return false
        }
    }

    /// Ends without a choice.
    func cancel() {
        timer?.invalidate()
        timer = nil
        panel?.removeFromSuperview()
        panel = nil
        selected = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func finish() {
        let choice = selected.map { listed[$0].file }
        cancel()
        // Closed meanwhile, it must not come back.
        if let choice, choice != listed.first?.file, files().contains(where: { $0.file == choice }) { onOpen?(choice) }
    }

    private func step(_ step: Int) {
        if let selected {
            select((selected + step + listed.count) % listed.count)
            if panel == nil { showPanel() }
            return
        }
        listed = files()
        guard listed.count > 1 else { return }
        selected = step > 0 ? 1 : listed.count - 1
        // Whoever has the keyboard then gets the release of ⌃.
        observers = [(NSWindow.didResignKeyNotification, host?.window), (NSWindow.willCloseNotification, host?.window),
                     (NSApplication.didResignActiveNotification, NSApp)].map { name, object in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPanel() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func select(_ index: Int) {
        selected = index
        panel?.select(index, scrolls: true)
    }

    private func showPanel() {
        guard let host, let selected, panel == nil else { return }
        timer?.invalidate()
        let panel = SwitcherPanel(listed)
        panel.onHover = { [weak self] in
            self?.selected = $0
            self?.panel?.select($0, scrolls: false)
        }
        panel.onPick = { [weak self] in
            self?.selected = $0
            self?.finish()
        }
        self.panel = panel
        let room = host.isFlipped ? host.bounds : NSRect(origin: .zero, size: host.bounds.size)
        var frame = NSRect(panel: panel.fittingSize, in: room)
        frame.origin.y = ((room.height - frame.height) / 3).rounded()
        if !host.isFlipped { frame.origin.y = room.height - frame.maxY }
        panel.frame = frame
        panel.autoresizingMask = [.minXMargin, .maxXMargin]
        host.addSubview(panel)
        panel.select(selected, scrolls: true)
    }
}

/// The list of files. It has the looks of a pile's.
@MainActor final class SwitcherPanel: NSView {
    var onHover: ((Int) -> Void)?
    var onPick: ((Int) -> Void)?
    private(set) var rows: [SwitcherRow] = []
    private let scroller = NSScrollView()
    private let column = FlippedView()
    private static let padding: CGFloat = 4

    init(_ files: [ListedFile]) {
        super.init(frame: .zero)
        rows = files.enumerated().map { index, file in
            let row = SwitcherRow(file, number: index + 1, of: files.count)
            row.onHover = { [unowned self] in onHover?(index) }
            row.onPick = { [unowned self] in onPick?(index) }
            return row
        }
        column.subviews = rows
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.scrollerStyle = .overlay
        scroller.documentView = column
        addSubview(scroller)
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel("Recent files")
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        let widest = rows.map(\.naturalWidth).max() ?? 0
        return NSSize(width: min(max(widest + 2 * Self.padding, 240), 380),
                      height: CGFloat(min(rows.count, PileListPanel.maxRows)) * ListRow.height + 2 * Self.padding)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        scroller.frame = bounds.insetBy(dx: Self.padding, dy: Self.padding)
        column.frame = NSRect(x: 0, y: 0, width: scroller.frame.width, height: CGFloat(rows.count) * ListRow.height)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(index) * ListRow.height, width: column.frame.width, height: ListRow.height)
        }
    }

    func select(_ index: Int, scrolls: Bool) {
        for (i, row) in rows.enumerated() { row.isSelected = i == index }
        guard scrolls else { return }
        rows[index].scrollToVisible(rows[index].bounds)
        // The keyboard stays in the text, so VoiceOver has to be told where to look.
        NSAccessibility.post(element: rows[index], notification: .focusedUIElementChanged)
    }

    override func draw(_ dirtyRect: NSRect) { drawMenuCard() }
}

@MainActor final class SwitcherRow: PressableView {
    let file: ListedFile
    var onHover: (() -> Void)?
    var onPick: (() -> Void)?
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    private static let textStart: CGFloat = 30, end: CGFloat = 22

    init(_ file: ListedFile, number: Int, of count: Int) {
        self.file = file
        super.init(frame: .zero)
        toolTip = file.file.path
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel("\(file.name), \(file.folder), \(number) of \(count)\(file.isChanged ? ", changed" : "")")
        // Only a pointer that moves: the panel may well come up under one that lies still.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func mouseMoved(with event: NSEvent) { onHover?() }
    override func clicked(from start: NSPoint, to end: NSPoint, count: Int) { onPick?() }

    override func accessibilityPerformPress() -> Bool {
        onPick?()
        return true
    }

    private var texts: (name: NSAttributedString, folder: NSAttributedString) {
        (.line(file.name.onOneLine, font: .systemFont(ofSize: 13), color: .labelColor),
         .line(file.folder.onOneLine, font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
    }

    var naturalWidth: CGFloat {
        let (name, folder) = texts
        return Self.textStart + ceil(name.size().width) + TabLayout.textGap + ceil(folder.size().width) + Self.end
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        drawSymbol("doc.text", in: NSRect(x: 8, y: 0, width: 16, height: bounds.height), size: 12)
        if file.isChanged { drawDot(at: NSPoint(x: bounds.maxX - 12, y: bounds.midY)) }
        let (name, folder) = texts
        let room = NSRect(x: Self.textStart, y: 0, width: bounds.width - Self.end - Self.textStart, height: bounds.height)
        drawLine(name, detail: folder, in: room) { name, folder, room in
            let room = room - TabLayout.textGap, folder = min(folder, max(room - name, room * 0.45))
            return TabLayout.Texts(name: min(name, room - folder), detail: folder)
        }
    }
}
