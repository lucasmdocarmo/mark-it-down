import AppKit

// What the panels over the page have in common.

extension NSText {
    /// What is searched for, or put in its place, must not be corrected behind the owner's back.
    fileprivate func takeAsTyped() {
        guard let editor = self as? NSTextView else { return }
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
    }
}

final class PlainTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        defer { currentEditor()?.takeAsTyped() }
        return super.becomeFirstResponder()
    }
}

final class PlainSearchField: NSSearchField {
    override func becomeFirstResponder() -> Bool {
        defer { currentEditor()?.takeAsTyped() }
        return super.becomeFirstResponder()
    }

    func setUp(label: String, delegate: any NSSearchFieldDelegate) {
        placeholderString = label
        setAccessibilityLabel(label)
        self.delegate = delegate
        focusRingType = .none
    }
}

extension NSScrollView {
    /// A plain list with one column.
    func setUp(around table: NSTableView, label: String) {
        table.addTableColumn(NSTableColumn())
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        table.setAccessibilityLabel(label)
        documentView = table
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
    }
}

extension NSView {
    func drawMenuCard() {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: hairline / 2, dy: hairline / 2), xRadius: 8, yRadius: 8)
        shape.lineWidth = hairline
        NSColor.panel.setFill()
        shape.fill()
        NSColor.tertiaryLabelColor.setStroke()
        shape.stroke()
    }
}

extension NSRect {
    /// For a panel of this size at the top of `room`, in the middle, with a little space around it.
    /// `room` is in flipped coordinates.
    init(panel size: NSSize, in room: NSRect) {
        let width = min(size.width, room.width - 16)
        self.init(x: room.minX + ((room.width - width) / 2).rounded(), y: room.minY + 8,
                  width: max(width, 0), height: max(min(size.height, room.height - 16), 0))
    }
}
