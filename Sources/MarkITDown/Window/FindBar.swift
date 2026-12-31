import AppKit

/// Finds and replaces in the shown file. It stands above the page; the page does the searching.
@MainActor final class FindBar: NSView {
    /// Hands a request on to the page.
    var send: (FindRequest) -> Void = { _ in }
    /// The bar should go away.
    var onClose: (() -> Void)?
    /// `fittingHeight` has changed.
    var onResize: (() -> Void)?

    /// Whether the shown file can be changed where it is shown: in Contents, and not read-only.
    var canReplace = false {
        didSet {
            guard canReplace != oldValue else { return }
            if !canReplace, replacement.currentEditor() != nil { window?.makeFirstResponder(field) }
            replaceRow.forEach { $0.isHidden = !canReplace }
            onResize?()
        }
    }

    let field = PlainSearchField()
    let replacement = PlainTextField()
    let matchCase = FindToggle("Aa", "Match case")
    let wholeWord = FindToggle("W", "Whole word")
    let isRegexp = FindToggle(".*", "Regular expression")
    let status = NSTextField(labelWithString: "")
    let previousButton = NSButton(), nextButton = NSButton(), closeButton = NSButton()
    let replaceButton = NSButton(), replaceAllButton = NSButton()
    private var replaceRow: [NSControl] { [replacement, replaceButton, replaceAllButton] }

    /// Counted for all windows together, so that no page ever gets a number twice.
    private static var searches = 0
    /// The number of the present search. Nil while the page has none.
    private var search: Int?

    init() {
        super.init(frame: .zero)
        field.setUp(label: "Find", delegate: self)
        replacement.placeholderString = "Replace with"
        replacement.setAccessibilityLabel("Replace with")
        replacement.delegate = self
        replacement.focusRingType = .none
        replacement.bezelStyle = .roundedBezel
        replacement.cell?.usesSingleLineMode = true
        replacement.cell?.isScrollable = true
        status.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail

        for toggle in [matchCase, wholeWord, isRegexp] {
            toggle.target = self
            toggle.action = #selector(optionChanged)
        }
        for (button, symbol, label, action) in [
            (previousButton, "chevron.up", "Previous match", #selector(findPrevious)),
            (nextButton, "chevron.down", "Next match", #selector(findNext)),
            (closeButton, "xmark", "Close", #selector(close)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.isBordered = false
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
            button.action = action
        }
        for (button, title, action) in [
            (replaceButton, "Replace", #selector(replaceOne)), (replaceAllButton, "Replace All", #selector(replaceAll)),
        ] {
            button.title = title
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.target = self
            button.action = action
        }
        [field, status, matchCase, wholeWord, isRegexp, previousButton, nextButton, closeButton].forEach(addSubview)
        replaceRow.forEach(addSubview)
        replaceRow.forEach { $0.isHidden = true }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find in the file")
        showStatus("", canStep: false)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: Commands

    /// ⌘F. Call it once the bar is in the window.
    func start() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
        if search == nil { startSearch(.stay) }
    }

    /// ⌘G.
    @objc func findNext() { step(forward: true) }

    /// ⇧⌘G.
    @objc func findPrevious() { step(forward: false) }

    /// ⌘E, with the text selected in the page.
    func find(selection: String) {
        guard !selection.isEmpty else { return NSSound.beep() }
        field.stringValue = selection
        isRegexp.state = .off
        startSearch(.stay)
    }

    /// Another file is shown, or the page was loaded anew: looks for the same there, without going anywhere.
    func fileChanged() {
        if search != nil { startSearch(.stay) }
    }

    @objc func close() {
        search = nil
        showStatus("", canStep: false)
        send(.close)
        onClose?()
    }

    private func startSearch(_ move: FindMove) {
        Self.searches += 1
        search = Self.searches
        let query = FindQuery(text: field.stringValue, matchCase: matchCase.state == .on,
                              wholeWord: wholeWord.state == .on, isRegexp: isRegexp.state == .on)
        if query.text.isEmpty { showStatus("", canStep: false) }
        send(.search(Self.searches, query, move: move))
    }

    private func step(forward: Bool) {
        guard !field.stringValue.isEmpty else { return NSSound.beep() }
        guard let search else { return startSearch(forward ? .next : .previous) }
        send(.step(search: search, forward: forward))
    }

    @objc private func optionChanged() { startSearch(.here) }

    @objc private func replaceOne() { replace(all: false) }
    @objc private func replaceAll() { replace(all: true) }

    private func replace(all: Bool) {
        guard canReplace, let search, !field.stringValue.isEmpty else { return NSSound.beep() }
        send(.replace(search: search, with: replacement.stringValue, all: all))
    }

    // MARK: Status

    func show(_ report: FindReport) {
        guard report.search == search, !field.stringValue.isEmpty else { return }
        let count = report.count.formatted() + (report.more ? "+" : "")
        let text = switch report.state {
        case .busy: "Working…"
        case .invalid: "Not an expression"
        case .stopped: "Too slow, stopped"
        case .changed: "Text changed"
        case .done:
            if let replaced = report.replaced { "\(replaced.formatted()) replaced" }
            else if report.count == 0 { "No matches" }
            else if report.current == 0 || report.current > report.count { count }
            else { "\(report.current.formatted()) of \(count)" }
        }
        showStatus(text, canStep: report.count > 0)
        status.toolTip = switch report.state {
        case .invalid: "This is not a complete regular expression."
        case .stopped: "This took too long, or a line is too long for an expression. Try a simpler one, or plain text."
        case .changed: "The text has changed meanwhile, so nothing was replaced. Look at the matches and try again."
        default: nil
        }
        if report.state != .busy {
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
                .announcement: status.toolTip ?? text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
        }
    }

    private func showStatus(_ text: String, canStep: Bool) {
        status.stringValue = text
        status.toolTip = nil
        [previousButton, nextButton, replaceButton, replaceAllButton].forEach { $0.isEnabled = canStep }
    }

    // MARK: Looks

    private static let rowHeight: CGFloat = 36

    var fittingHeight: CGFloat { canReplace ? 2 * Self.rowHeight - 4 : Self.rowHeight }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        var right = size.width - 8
        func place(_ view: NSView, width: CGFloat, gap: CGFloat = 2) {
            right -= width
            view.frame = NSRect(x: right, y: 6, width: width, height: 24)
            right -= gap
        }
        place(closeButton, width: 24)
        place(nextButton, width: 24, gap: 0)
        place(previousButton, width: 24, gap: 4)
        place(isRegexp, width: 26)
        place(wholeWord, width: 26)
        place(matchCase, width: 26, gap: 6)
        // Always as wide, so that the field stays as it is while the owner types into it.
        place(status, width: 106, gap: 6)
        status.frame.origin.y = 11
        status.frame.size.height = 14
        field.frame = NSRect(x: 8, y: 6, height: 24, to: right)

        right = size.width - 8
        for button in [replaceAllButton, replaceButton] {
            let wanted = button.fittingSize
            place(button, width: wanted.width, gap: 6)
            // Its shadow is part of the frame but not of what is to be in the middle.
            let shown = button.alignmentRect(forFrame: NSRect(origin: .zero, size: wanted))
            button.frame.origin.y = Self.rowHeight + 12 - shown.midY
            button.frame.size.height = wanted.height
        }
        replacement.frame = NSRect(x: 8, y: Self.rowHeight, height: 24, to: right)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.chrome.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline).fill()
    }
}

extension FindBar: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSObject == field { startSearch(.here) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline) where control == replacement: replaceOne()
        case #selector(NSResponder.insertNewline):
            step(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
        case #selector(NSResponder.cancelOperation): close()
        default: return false
        }
        return true
    }
}

/// An option that is on or off.
@MainActor final class FindToggle: NSButton {
    init(_ title: String, _ label: String) {
        super.init(frame: .zero)
        self.title = title
        setButtonType(.toggle)
        isBordered = false
        font = .systemFont(ofSize: 12, weight: .medium)
        toolTip = label
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let isOn = state == .on
        if isOn { fillRounded(bounds.insetBy(dx: 1, dy: 2), .controlAccentColor.withAlphaComponent(0.18)) }
        let text = NSAttributedString.line(title, font: font!, color: isOn ? .controlAccentColor : .secondaryLabelColor)
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
