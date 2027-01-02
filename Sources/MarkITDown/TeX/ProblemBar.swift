import AppKit
import MarkITDownCore

extension TeXEngine {
    var title: String {
        switch self {
        case .pdflatex: "pdfLaTeX"
        case .xelatex: "XeLaTeX"
        case .lualatex: "LuaLaTeX"
        case .tectonic: "Tectonic"
        }
    }
}

/// Under the text of a TeX project, or under the PDF when that is alone: how the last compile went. A click on the
/// counts opens the list of problems above it. Everything TeX said came from the document, so it is shown as plain
/// text, on few lines and cut to a length.
@MainActor final class ProblemBar: NSView {
    static let height: CGFloat = 28
    /// More rows than this help nobody, and take long to make.
    private static let most = 200

    var onResize: () -> Void = {}
    var onJump: (TeXProblem) -> Void = { _ in }
    var onLog: (URL) -> Void = { _ in }
    var onStop: () -> Void = {}
    var onCopy: (String) -> Void = { _ in }
    /// What widens the project to hold a file that is outside it, if that can be done.
    var include: (TeXProblem) -> (() -> Void)? = { _ in nil }
    /// What changes the project's engine, for a package that TeX Live lacks. Nil where there is no Tectonic.
    var tryTectonic: () -> (() -> Void)? = { nil }

    private(set) var isOpen = false
    private(set) var showsLayout = false
    let summary = NSButton()
    /// Why the compile made nothing, while an older PDF is there.
    let note = NSTextField(labelWithString: "")
    private(set) var noteButtons: [NSButton] = []
    let status = NSTextField(labelWithString: "")
    let stop = NSButton(title: "Stop", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let scroll = NSScrollView()
    private let column = ProblemColumn()
    private var columnWidth: NSLayoutConstraint!

    private var problems: [TeXProblem] = []
    private var log: URL?
    private var noteActions: [() -> Void] = []
    private weak var job: TeXJob?

    var rows: [ProblemRow] { column.arrangedSubviews.compactMap { $0 as? ProblemRow } }
    private(set) var layoutButton: NSButton?
    private(set) var logButton: NSButton?

    init() {
        super.init(frame: .zero)
        for button in [summary, stop] {
            button.isBordered = false
            button.target = self
            button.font = .systemFont(ofSize: 12)
        }
        summary.action = #selector(toggle)
        stop.action = #selector(pressedStop)
        stop.contentTintColor = .controlAccentColor
        for label in [note, status] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel("Compiling")
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        columnWidth = column.widthAnchor.constraint(equalToConstant: 300)
        columnWidth.isActive = true
        scroll.documentView = column
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        column.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
        column.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor).isActive = true
        scroll.isHidden = true
        [scroll, summary, note, status, spinner, stop].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Problems")
        show(nil, trouble: nil)
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - Self.height, width: bounds.width, height: hairline).fill()
        if isOpen { NSRect(x: 0, y: 0, width: bounds.width, height: hairline).fill() }
    }

    // MARK: - The job

    /// Called at each change of the job. The rows are made again only when what they say changes.
    func show(_ job: TeXJob?, trouble: (words: String, buttons: [(String, () -> Void)])?) {
        if job !== self.job {
            self.job = job
            (isOpen, showsLayout) = (false, false)
        }
        let last = job?.last
        let found = (last?.problems ?? []).enumerated()
            .sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
        let words = trouble?.words ?? ""
        // Each compile's log has a name of its own, and the rows don't show it: only whether there is one.
        let isSame = found == problems && words == note.stringValue && (last?.log == nil) == (log == nil)
        (problems, log) = (found, last?.log)

        note.stringValue = words
        note.toolTip = trouble?.words
        noteActions = trouble?.buttons.map(\.1) ?? []
        if noteButtons.map(\.title) != trouble?.buttons.map(\.0) ?? [] {
            noteButtons.forEach { $0.removeFromSuperview() }
            noteButtons = (trouble?.buttons ?? []).enumerated().map { index, button in
                let made = NSButton(title: button.0, target: self, action: #selector(pressedNote))
                made.tag = index
                made.controlSize = .small
                made.bezelStyle = .rounded
                addSubview(made)
                return made
            }
        }

        let errors = count(.error), warnings = count(.warning)
        var counts: [String] = []
        if errors > 0 { counts.append("✕ \(errors) \(errors == 1 ? "error" : "errors")") }
        if warnings > 0 { counts.append("⚠ \(warnings) \(warnings == 1 ? "warning" : "warnings")") }
        if counts.isEmpty, let last { counts = [last.failure == nil ? "✓ No problems" : "✕ Failed"] }
        summary.title = counts.joined(separator: "  ")
        summary.setAccessibilityLabel(counts.joined(separator: ", ")
            .replacingOccurrences(of: "✕ ", with: "").replacingOccurrences(of: "⚠ ", with: "")
            .replacingOccurrences(of: "✓ ", with: "") + ". List of problems")

        var isRunning = false
        if case .running? = job?.phase { isRunning = true }
        if isRunning { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        stop.isHidden = !isRunning
        if let download = job?.download {
            status.stringValue = "Downloading \(download.done) of \(download.total) files"
        } else if let last, last.failure == nil {
            status.stringValue = "\(last.engine.title) · \(String(format: "%.1f", last.seconds)) s"
        } else {
            status.stringValue = last?.engine.title ?? ""
        }

        if !isSame, isOpen { build() }
        if job == nil { isOpen = false }
        scroll.isHidden = !isOpen
        needsLayout = true
        needsDisplay = true
        onResize()
    }

    private func count(_ kind: TeXProblem.Kind) -> Int { problems.count { $0.kind == kind } }

    // MARK: - The list

    @objc func toggle() {
        guard job != nil else { return }
        isOpen.toggle()
        if isOpen { build() }
        scroll.isHidden = !isOpen
        summary.setAccessibilityValue(isOpen ? "open" : "closed")
        needsDisplay = true
        onResize()
    }

    @objc private func toggleLayout() {
        showsLayout.toggle()
        build()
        onResize()
    }

    private func build() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        (layoutButton, logButton) = (nil, nil)
        func add(_ view: NSView) {
            column.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        /// In line with the words of the rows.
        func indented(_ view: NSView) {
            let line = NSStackView(views: [view])
            line.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            add(line)
        }
        func line(_ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            button.isBordered = false
            button.contentTintColor = .controlAccentColor
            button.alignment = .left
            button.font = .systemFont(ofSize: 12)
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return button
        }
        if log != nil {
            let button = line("Open Log", #selector(pressedLog))
            indented(button)
            logButton = button
        }
        if !note.stringValue.isEmpty {
            let words = NSTextField(wrappingLabelWithString: note.stringValue)
            words.font = .systemFont(ofSize: 12)
            indented(words)
        }
        let layout = count(.layout)
        for problem in problems.filter({ $0.kind != .layout }).prefix(Self.most) { add(row(problem)) }
        if layout > 0 {
            let title = "\(showsLayout ? "▾" : "▸") \(layout) layout \(layout == 1 ? "remark" : "remarks")"
            let button = line(title, #selector(toggleLayout))
            button.setAccessibilityLabel("\(layout) layout \(layout == 1 ? "remark" : "remarks")")
            button.setAccessibilityValue(showsLayout ? "shown" : "folded away")
            indented(button)
            layoutButton = button
            if showsLayout { for problem in problems.filter({ $0.kind == .layout }).prefix(Self.most) { add(row(problem)) } }
        }
        let shownErrors = problems.count - (showsLayout ? 0 : layout)
        if shownErrors > Self.most {
            add(NSTextField(labelWithString: "Only the first \(Self.most) of each are listed. The log has them all."))
        }
    }

    private func row(_ problem: TeXProblem) -> ProblemRow {
        var buttons: [(String, () -> Void)] = []
        if let command = problem.installCommand {
            buttons.append(("Copy", { [weak self] in self?.onCopy(command) }))
            if let other = tryTectonic() { buttons.append(("Try With Tectonic", other)) }
        }
        if problem.foldersUp > 0, let widen = include(problem) { buttons.append(("Include the Folder Above", widen)) }
        return ProblemRow(problem, buttons: buttons) { [weak self] in self?.onJump(problem) }
    }

    @objc private func pressedLog() { if let log { onLog(log) } }
    @objc private func pressedStop() { onStop() }
    @objc private func pressedNote(_ button: NSButton) {
        if noteActions.indices.contains(button.tag) { noteActions[button.tag]() }
    }

    // MARK: - Layout

    /// Of the bar and, while it is open, the list, which takes at most 40 % of `available`.
    func height(width: CGFloat, available: CGFloat) -> CGFloat {
        guard isOpen else { return Self.height }
        columnWidth.constant = max(width - 2, 100)
        column.layoutSubtreeIfNeeded()
        return Self.height + min(column.fittingSize.height, (available * 0.4).rounded(.down))
    }

    override func layout() {
        super.layout()
        let top = bounds.height - Self.height
        scroll.frame = NSRect(x: 0, y: hairline, width: bounds.width, height: max(top - hairline, 0))
        func place(_ view: NSView, x: CGFloat, width: CGFloat) {
            let height = ceil(view.intrinsicContentSize.height)
            view.frame = NSRect(x: x, y: top + (Self.height - height) / 2, width: width, height: height)
        }
        var start: CGFloat = 12, end = bounds.width - 12
        if !stop.isHidden {
            let width = ceil(stop.intrinsicContentSize.width)
            place(stop, x: end - width, width: width)
            end -= width + 8
            spinner.frame = NSRect(x: end - 16, y: top + 6, width: 16, height: 16)
            end -= 24
        }
        let counts = summary.title.isEmpty ? 0 : ceil(summary.intrinsicContentSize.width)
        place(summary, x: start, width: counts)
        start += counts + 12
        let buttons = noteButtons.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) + 6 }
        // The engine and the time give way to what went wrong.
        let words = status.textWidth
        status.isHidden = words > end - start - buttons - (note.stringValue.isEmpty ? 0 : 80)
        if !status.isHidden {
            place(status, x: end - words, width: words)
            end -= words + 12
        }
        let room = max(min(note.textWidth, end - start - buttons), 0)
        place(note, x: start, width: room)
        start += room + 6
        for button in noteButtons {
            let width = ceil(button.intrinsicContentSize.width)
            place(button, x: start, width: width)
            start += width + 6
        }
    }
}

/// The list reads from the top.
private final class ProblemColumn: NSStackView {
    override var isFlipped: Bool { true }
}

/// One problem: its kind, file and line, the advice, and TeX's own words. To a screen reader it is one element.
@MainActor final class ProblemRow: NSView {
    private let jump: () -> Void
    private var actions: [() -> Void] = []
    private(set) var buttons: [NSButton] = []
    /// What is read out, and what the row shows, line by line.
    let words: [String]

    init(_ problem: TeXProblem, buttons given: [(String, () -> Void)], jump: @escaping () -> Void) {
        self.jump = jump
        // A mark and a word, so that color is not what tells the kinds apart.
        let (mark, kind) = switch problem.kind {
        case .error: ("✕", "Error")
        case .warning: ("⚠", "Warning")
        case .layout: ("▭", "Layout")
        }
        func short(_ text: String, _ most: Int) -> String {
            let line = String(text.prefix(most + 1)).onOneLine
            return line.count > most ? String(line.prefix(most)) + "…" : line
        }
        var place: [String] = []
        if let path = problem.path { place.append(short((path as NSString).lastPathComponent, 60)) }
        if let line = problem.line { place.append("line \(line)") }
        let title = ([kind] + (place.isEmpty ? [] : [place.joined(separator: ", ")])).joined(separator: " · ")
        let advice = problem.advice.map { short($0, 300) }, message = short(problem.message, 300)
        words = [title, advice, "TeX: " + message].compactMap { $0 }
        super.init(frame: .zero)

        var views: [NSView] = words.enumerated().map { index, text in
            let label = NSTextField(wrappingLabelWithString: index == 0 ? "\(mark) \(text)" : text)
            label.font = .systemFont(ofSize: 12, weight: index == 0 ? .medium : .regular)
            if text.hasPrefix("TeX: ") { label.textColor = .secondaryLabelColor }
            label.isSelectable = false
            label.maximumNumberOfLines = 6
            label.setAccessibilityElement(false)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return label
        }
        actions = given.map(\.1)
        buttons = given.enumerated().map { index, button in
            let made = NSButton(title: button.0, target: self, action: #selector(pressed))
            made.tag = index
            made.controlSize = .small
            return made
        }
        if !buttons.isEmpty {
            let line = NSStackView(views: buttons)
            line.spacing = 8
            views.append(line)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        for label in views.prefix(words.count) {
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(words.joined(separator: ". "))
        setAccessibilityChildren(buttons)
        setAccessibilityCustomActions(zip(given, actions).map { pair, action in
            NSAccessibilityCustomAction(name: pair.0) {
                action()
                return true
            }
        })
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    /// The words are part of the row; only the buttons take their own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { jump() }
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " || event.specialKey == .carriageReturn { return jump() }
        super.keyDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        jump()
        return true
    }

    @objc private func pressed(_ button: NSButton) {
        if actions.indices.contains(button.tag) { actions[button.tag]() }
    }
}
