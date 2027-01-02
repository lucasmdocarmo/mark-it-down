import AppKit
import MarkITDownCore

/// What stands under the tabs: the view switch, a bar when something is wrong with the file, and the page.
@MainActor final class PageView: NSView {
    static let headerHeight: CGFloat = 36

    let header = PageHeader()
    let finder = FindBar()
    private var barTop: NSLayoutConstraint?
    var showsFinder = false { didSet { if showsFinder != oldValue { placeFinder() } } }
    private let web: NSView
    private(set) var bar: ConflictBar?
    private var question: ConflictBar.Question?
    let message = PageMessage()
    /// Of a TeX file: its PDF, which stands beside the text or in its place.
    var side: PDFSide? {
        didSet {
            guard side !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let side { addSubview(side, positioned: .below, relativeTo: divider) }
            header.hasSide = side != nil
            problems.isHidden = side == nil
            place()
        }
    }
    /// What is wanted for the file, which a narrow page may not be able to show. Means nothing without `side`.
    var sideMode = ViewMode.contents { didSet { if sideMode != oldValue { place() } } }
    let divider = TextDivider()
    /// Of a TeX project: it has its place whenever there is a side, so that nothing moves when it is filled.
    let problems = ProblemBar()
    /// Of the width, for the text, side by side.
    var share = 0.5 { didSet { if share != oldValue { place() } } }
    var onShare: (Double) -> Void = { _ in }
    /// The text beside the PDF has another width now, or there is none beside it any more.
    var onTextWidth: () -> Void = {}
    /// Of the text while the PDF is beside it.
    private(set) var textWidth: CGFloat?

    var isWide: Bool { bounds.width >= LayoutMode.sideWidth }
    var shownMode: ViewMode { side == nil || sideMode == .side && !isWide ? .contents : sideMode }
    /// Left and right of the switch and of the bar.
    var margin: CGFloat = 48 {
        didSet {
            header.margin = margin
            bar?.margin = margin
        }
    }

    init(web: NSView) {
        self.web = web
        super.init(frame: .zero)
        [web, header, finder, message, divider, problems].forEach(addSubview)
        problems.isHidden = true
        problems.onResize = { [unowned self] in needsLayout = true }
        divider.isHidden = true
        divider.onMove = { [unowned self] in moveDivider(by: $0) }
        finder.isHidden = true
        finder.onResize = { [unowned self] in placeFinder() }
        header.isHidden = true
        message.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        bounds.fill()
    }

    /// Nil takes the bar away. The same question again leaves it, and a press on it, alone.
    func ask(_ question: ConflictBar.Question?, onAnswer: @escaping (ConflictBar.Answer) -> Void) {
        guard question != self.question else { return }
        self.question = question
        bar?.removeFromSuperview()
        bar = question.map { ConflictBar($0, onAnswer: onAnswer) }
        if let bar {
            bar.margin = margin
            bar.translatesAutoresizingMaskIntoConstraints = false
            addSubview(bar)
            let top = bar.topAnchor.constraint(equalTo: topAnchor, constant: Self.headerHeight + finderHeight)
            barTop = top
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: leadingAnchor), bar.trailingAnchor.constraint(equalTo: trailingAnchor),
                top,
            ])
        }
        needsLayout = true
    }

    private var finderHeight: CGFloat { showsFinder ? finder.fittingHeight : 0 }

    private func placeFinder() {
        finder.isHidden = !showsFinder
        barTop?.constant = Self.headerHeight + finderHeight
        needsLayout = true
    }

    /// In place of the text, which is hidden meanwhile.
    func say(_ text: String?, button: String? = nil, action: @escaping () -> Void = {}) {
        message.show(text ?? "", button: button, action: action)
        message.isHidden = text == nil
        place()
    }

    private func place() {
        showParts()
        needsLayout = true
    }

    /// Which of the text, the divider and the PDF are there to be seen.
    private func showParts() {
        let shown = shownMode, isSaying = !message.isHidden
        web.isHidden = isSaying || shown == .preview
        side?.isHidden = shown == .contents || isSaying && shown == .preview
        divider.isHidden = shown != .side
        if side != nil {
            header.offersBeside = isWide
            header.mode = shown
        }
    }

    private func moveDivider(by distance: CGFloat) {
        guard let textWidth else { return }
        let total = bounds.width - hairline
        guard total > 0 else { return }
        share = LayoutMode.textWidth(share: (textWidth + distance) / total, of: total) / total
        layoutSubtreeIfNeeded()
        onShare(share)
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        finder.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: finderHeight)
        let top = (header.isHidden ? 0 : Self.headerHeight + finderHeight) + (bar?.frame.height ?? 0)
        let body = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        var text = body, beside: CGFloat?
        // A new width can take the text from beside the PDF, or bring it back.
        if side != nil { showParts() }
        if shownMode == .side {
            let total = max(bounds.width - hairline, 0)
            text.size.width = LayoutMode.textWidth(share: share, of: total)
            beside = text.width
            side?.frame = NSRect(x: text.width + hairline, y: top, width: total - text.width, height: body.height)
            divider.frame = NSRect(x: text.width + hairline / 2 - 3, y: top, width: 6, height: body.height)
        } else {
            side?.frame = body
        }
        var alone = body
        if side != nil {
            // Under the text, or under the PDF when that is alone. The list opens over what is above.
            let column = shownMode == .preview ? body : text
            if shownMode == .preview {
                alone.size.height = max(body.height - ProblemBar.height, 0)
                side?.frame = alone
            } else {
                text.size.height = max(text.height - ProblemBar.height, 0)
            }
            let height = problems.height(width: column.width, available: body.height)
            problems.frame = NSRect(x: column.minX, y: body.maxY - height, width: column.width, height: height)
        }
        web.frame = text
        message.frame = shownMode == .preview ? alone : text
        if beside != textWidth {
            textWidth = beside
            onTextWidth()
        }
    }
}

/// The folder of a split, Contents | Preview, whether the file is locked, and the number of words.
@MainActor final class PageHeader: NSView {
    var onMode: (ViewMode) -> Void = { _ in }
    let contents = SwitchButton("Contents"), preview = SwitchButton("Preview")
    /// The middle one, for a TeX file in a wide pane.
    let beside = SwitchButton("Side by Side")
    /// The third choice is the PDF of a TeX file, not a preview.
    var hasSide = false {
        didSet {
            guard hasSide != oldValue else { return }
            preview.name = hasSide ? "PDF" : "Preview"
            if !hasSide { offersBeside = false }
            needsLayout = true
        }
    }
    var offersBeside = false {
        didSet {
            guard offersBeside != oldValue else { return }
            beside.isHidden = !offersBeside || !hasFile
            needsLayout = true
        }
    }
    let words = NSTextField(labelWithString: ""), lock = NSTextField(labelWithString: "Read-only")
    var margin: CGFloat = 48 { didSet { needsLayout = true } }
    var showsWordCount = true { didSet { needsLayout = true } }

    let folder = NSButton()
    var onFolder: () -> Void = {}
    /// Shows the menu of folders under the button. A test looks at the menu without showing it.
    var popUp: (NSMenu, NSButton) -> Void = { menu, button in
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height), in: button)
    }

    /// Nil without a split, which leaves no button.
    var folderName: String? {
        didSet {
            // Told at each key that moves the cursor, so nothing is laid out again without a change. So below, too.
            guard folderName != oldValue else { return }
            folder.title = folderName ?? ""
            folder.setAccessibilityLabel(folderName.map { "Folder \($0)" })
            needsLayout = true
        }
    }

    /// A pane of a split shows its folder's name also without a file, and nothing else then.
    var hasFile = true {
        didSet {
            guard hasFile != oldValue else { return }
            (contents.isHidden, preview.isHidden, beside.isHidden) = (!hasFile, !hasFile, !hasFile || !offersBeside)
            if !hasFile { setLock(false, reason: nil) }
            // Without the switch this is no group of radio buttons.
            setAccessibilityElement(hasFile)
            needsLayout = true
        }
    }

    /// Nil until it was counted.
    var wordCount: Int? {
        didSet {
            guard wordCount != oldValue else { return }
            words.stringValue = wordCount.map { "\($0.formatted()) \($0 == 1 ? "word" : "words")" } ?? ""
            needsLayout = true
        }
    }

    var mode = ViewMode.contents {
        didSet { (contents.isOn, beside.isOn, preview.isOn) = (mode == .contents, mode == .side, mode == .preview) }
    }

    /// `reason` is why the owner can't change that, if so.
    func setLock(_ isLocked: Bool, reason: String?) {
        guard lock.isHidden == isLocked || lock.toolTip != reason else { return }
        lock.isHidden = !isLocked
        lock.toolTip = reason
        lock.setAccessibilityHelp(reason)
        needsLayout = true
    }

    init() {
        super.init(frame: .zero)
        for label in [words, lock] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
        }
        words.setAccessibilityLabel("Word count")
        lock.isHidden = true
        beside.isHidden = true
        for button in [contents, beside, preview] {
            button.target = self
            button.action = #selector(pressed)
        }
        contents.isOn = true
        folder.isBordered = false
        folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folder.imagePosition = .imageLeading
        folder.font = .systemFont(ofSize: 12)
        folder.contentTintColor = .secondaryLabelColor
        folder.cell?.lineBreakMode = .byTruncatingTail
        folder.target = self
        folder.action = #selector(pressedFolder)
        folder.isHidden = true
        [folder, contents, beside, preview, lock, words].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel("View")
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }

    @objc private func pressed(_ button: SwitchButton) {
        onMode(button === contents ? .contents : button === beside ? .side : .preview)
    }

    @objc private func pressedFolder() { onFolder() }

    /// Under 60 px no name can be read, so only the picture of a folder is left.
    nonisolated static func folderWidth(wanted: CGFloat, room: CGFloat) -> CGFloat {
        room < 60 ? 22 : min(wanted, room)
    }

    override func layout() {
        super.layout()
        let first = ceil(contents.intrinsicContentSize.width), second = ceil(preview.intrinsicContentSize.width)
        let middle = hasFile && offersBeside ? ceil(beside.intrinsicContentSize.width) + 18 : 0
        let switchWidth = hasFile ? first + 18 + middle + second : 0
        let locked = lock.isHidden ? 0 : lock.textWidth + 14
        var start = margin
        folder.isHidden = folderName == nil
        if !folder.isHidden {
            folder.imagePosition = .imageLeading
            let room = bounds.width - 2 * margin - locked - (hasFile ? switchWidth + 18 : 0)
            let width = Self.folderWidth(wanted: ceil(folder.intrinsicContentSize.width), room: room)
            if width == 22 { folder.imagePosition = .imageOnly }
            // In the narrowest pane a locked file leaves no room even for the picture.
            folder.isHidden = width > room
            folder.frame = NSRect(x: margin, y: 0, width: width, height: bounds.height)
            if !folder.isHidden { start += width + 18 }
        }
        contents.frame = NSRect(x: start, y: 0, width: first, height: bounds.height)
        beside.frame = NSRect(x: start + first + 18, y: 0, width: max(middle - 18, 0), height: bounds.height)
        preview.frame = NSRect(x: start + first + 18 + middle, y: 0, width: second, height: bounds.height)
        var end = bounds.width - margin
        words.isHidden = !hasFile || !showsWordCount || wordCount == nil
        // Beside a folder's name the count goes when there is no room for both.
        if !folder.isHidden && !words.isHidden {
            words.isHidden = preview.frame.maxX + 14 + words.textWidth + locked > end
        }
        for label in [words, lock] where !label.isHidden {
            let width = label.textWidth, height = ceil(label.intrinsicContentSize.height)
            label.frame = NSRect(x: end - width, y: (bounds.height - height) / 2, width: width, height: height)
            end -= width + 14
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - hairline, width: bounds.width, height: hairline).fill()
    }
}

/// One side of the switch, underlined while it is on.
@MainActor final class SwitchButton: NSButton {
    var isOn = false { didSet { if isOn != oldValue { show() } } }

    /// Another one for the same button, as the third choice has.
    var name: String {
        get { title }
        set {
            title = newValue
            show()
            invalidateIntrinsicContentSize()
        }
    }

    init(_ title: String) {
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        setAccessibilityRole(.radioButton)
        show()
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var intrinsicContentSize: NSSize {
        // As wide as when it is on, so that the other one stays where it is.
        let widest = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
        return NSSize(width: widest.size().width + 2, height: PageView.headerHeight)
    }

    private func show() {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: isOn ? .medium : .regular),
            .foregroundColor: isOn ? NSColor.labelColor : .secondaryLabelColor])
        setAccessibilityValue(isOn ? 1 : 0)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isOn else { return }
        NSColor.controlAccentColor.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.height - 2 : 0, width: bounds.width, height: 2).fill()
    }
}

/// A line of text in the middle, with a button when there is something to do about it.
@MainActor final class PageMessage: NSView {
    private let label = NSTextField(wrappingLabelWithString: "")
    let button = NSButton()
    private var action: () -> Void = {}

    init() {
        super.init(frame: .zero)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(pressed)
        let column = NSStackView(views: [label, button])
        column.orientation = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 72),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    var text: String { label.stringValue }

    func show(_ text: String, button title: String?, action: @escaping () -> Void) {
        label.stringValue = text
        button.isHidden = title == nil
        button.title = title ?? ""
        self.action = action
    }

    @objc private func pressed() { action() }
}
