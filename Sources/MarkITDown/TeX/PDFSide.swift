import AppKit
import MarkITDownCore
import PDFKit

/// The PDF of a TeX project, or what is to be said in its place. PDFKit's view is made when there is a first PDF.
@MainActor final class PDFSide: NSView, @preconcurrency PDFViewDelegate {
    var openLink: (URL) -> Void = { _ in }
    /// For a project with more files than are compiled without a word.
    var compileAnyway: (FileID) -> Void = { _ in }
    /// The owner's answer about Tectonic's downloads.
    var allowDownloads: (Bool) -> Void = { _ in }

    private(set) var pdfView: PDFView?
    /// A double click on a page, counted from 0, in points from its top left.
    var onPoint: (Int, CGPoint) -> Void = { _, _ in }
    /// Over the PDF while it is from before the errors, unfinished, or behind the text.
    let old = NSTextField(labelWithString: "")
    /// Where a PDF was looked at.
    struct Place {
        let page: Int, point: NSPoint
        /// Nil where it fits the width.
        let scale: CGFloat?
    }
    /// Where the next PDF is to be looked at. It waits for a side that has a size.
    var restore: Place?
    var place: Place? {
        if let restore { return restore }
        guard let view = pdfView, let document = view.document, let here = view.currentDestination,
              let page = here.page else { return nil }
        return Place(page: document.index(for: page), point: here.point,
                     scale: view.autoScales ? nil : view.scaleFactor)
    }
    /// The highlight of the place that was asked for, while it lasts.
    private(set) var marks: [PDFAnnotation] = []
    private var unmark: Task<Void, Never>?
    private var index: (url: URL, sync: SyncTeX)?
    /// What is said, and the buttons under it.
    private(set) var text: String?
    private(set) var buttons: [NSButton] = []
    private var actions: [() -> Void] = []
    private weak var job: TeXJob?
    private var shownURL: URL?
    private let label = NSTextField(wrappingLabelWithString: "")
    private let column = NSStackView()

    init() {
        super.init(frame: .zero)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        column.orientation = .vertical
        column.spacing = 14
        column.setViews([label], in: .top)
        column.translatesAutoresizingMaskIntoConstraints = false
        column.isHidden = true
        addSubview(column)
        old.drawsBackground = true
        old.backgroundColor = .findHighlightColor
        old.textColor = .black
        old.font = .systemFont(ofSize: 11, weight: .medium)
        old.isHidden = true
        addSubview(old)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: centerXAnchor),
            column.topAnchor.constraint(equalTo: topAnchor, constant: 72),
            column.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
        ])
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var keyboardView: NSView { pdfView.map { $0.isHidden ? self : $0 } ?? self }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        bounds.fill()
    }

    override func layout() {
        super.layout()
        pdfView?.frame = bounds
        let size = old.intrinsicContentSize
        old.frame = NSRect(x: bounds.width - size.width - 24, y: 10, width: size.width, height: size.height)
        goBack()
    }

    // MARK: - The job

    /// Nil takes the PDF and the words away. Called again at each change of the job.
    func show(_ job: TeXJob?) {
        if job !== self.job {
            self.job = job
            shownURL = nil
            pdfView?.document = nil
        }
        old.isHidden = true
        guard let job else { return say(nil) }
        if let url = job.shown?.pdf, url != shownURL { load(url) }
        if pdfView?.document != nil {
            mark(job)
            return say(nil)
        }
        if job.phase != .idle {
            return say(job.download.map { "Downloading packages for Tectonic: \($0.done) of \($0.total) files…" }
                ?? "Compiling…")
        }
        guard let last = job.last else {
            return say("Not compiled yet.", buttons: [("Compile", { [weak job] in job?.compile() })])
        }
        if let trouble = trouble(last.failure, of: job) { return say(trouble.words, buttons: trouble.buttons) }
        let first = last.problems.first { $0.kind == .error }?.message
        say("No PDF came out." + (first.map { "\n\n\($0.onOneLine.prefix(300))" } ?? ""),
            buttons: [("Compile", { [weak job] in job?.compile() })])
    }

    /// What is wrong with the PDF that is shown, in its corner.
    private func mark(_ job: TeXJob) {
        let said: (words: String, spoken: String)? = if job.isOld {
            ("Old PDF", "Old PDF, from before the errors")
        } else if job.shown?.isUnfinished == true {
            ("Unfinished PDF", "Unfinished PDF, TeX had errors")
        } else if job.isBehind {
            ("Behind the text", "The PDF is behind the text")
        } else {
            nil
        }
        old.isHidden = said == nil
        guard let said, old.stringValue != " \(said.words) " else { return }
        old.stringValue = " \(said.words) "
        old.setAccessibilityLabel(said.spoken)
        needsLayout = true
    }

    /// Why a compile made nothing, and what can be done about it. The problem bar says it, too.
    func trouble(_ failure: TeXFailure?, of job: TeXJob) -> (words: String, buttons: [(String, () -> Void)])? {
        let compile: [(String, () -> Void)] = [("Compile", { [weak job] in job?.compile() })]
        switch failure {
        case nil: return nil
        case .noTeXLive:
            let other = job.settings.engine == .tectonic ? "" : " You can also choose Tectonic in LaTeX ▸ Engine."
            return ("TeX Live isn’t installed on this Mac. It is the set of programs that makes a PDF of a .tex file, "
                + "so nothing is compiled." + other, [("Look Again", { [weak job] in job?.lookForTeXLive() })])
        case .files(.tooManyFiles):
            let main = job.project.main
            return ("This project has more than 5,000 files. Nothing is compiled until you say so.",
                    [("Compile Anyway", { [weak self] in self?.compileAnyway(main) })])
        case .crowdedFolder:
            return ("The main file’s folder has more than 2,000 files beside it, too many to compile in. Move the "
                + "main file and what it needs into a folder of their own.", compile)
        case .needsConsent:
            let allow: (String, () -> Void) = ("Allow Downloads", { [weak self] in self?.allowDownloads(true) })
            switch job.mayDownload {
            case true?: return ("Tectonic has packages to download.", compile)
            case false?:
                return ("Tectonic can’t be used here without downloading packages from the internet, and that was "
                    + "not allowed.", [allow])
            case nil:
                return ("Tectonic, the TeX engine that comes with this app, has to download LaTeX packages from the "
                    + "internet (relay.fullyjustified.net): about 20 MB at first, and more when a document needs "
                    + "more. Nothing is downloaded until you allow it.",
                        [allow, ("Not Now", { [weak self] in self?.allowDownloads(false) })])
            }
        case .noNetwork:
            return ("Tectonic couldn’t download what this document needs. Check the internet connection.",
                    [("Try Again", { [weak job] in job?.compile() })])
        case .tectonicIsMissing:
            return ("This copy of the app has no Tectonic, so nothing is compiled with it.", [])
        case .noSandbox:
            return ("The sandbox that keeps TeX away from your other files is missing, so nothing is compiled.", [])
        case .missingProgram(let name): return ("TeX Live here has no \(name), which this document needs.", compile)
        case .timeout: return ("Compiling took too long and was stopped.", compile)
        case .tooLarge: return ("Compiling wrote too much and was stopped.", compile)
        case .tooMuchMemory:
            return ("Compiling took more than 4 GB of memory and was stopped. A loop that never ends can do that.",
                    compile)
        case .stopped: return ("Compiling was stopped.", compile)
        case .files(.mainIsGone): return ("The main file is not there any more.", compile)
        case .files(.notOurs): return ("The folder for TeX’s work can’t be used.", compile)
        }
    }

    /// In place of the PDF. Nil takes the words away.
    func say(_ text: String?, buttons: [(String, () -> Void)] = []) {
        column.isHidden = text == nil
        pdfView?.isHidden = text != nil
        actions = buttons.map(\.1)
        // The same again leaves the buttons, and a press on one, alone.
        guard text != self.text || buttons.map(\.0) != self.buttons.map(\.title) else { return }
        self.text = text
        label.stringValue = text ?? ""
        self.buttons = buttons.enumerated().map { index, button in
            let made = NSButton(title: button.0, target: self, action: #selector(pressed))
            made.tag = index
            return made
        }
        column.setViews([label] + self.buttons, in: .top)
    }

    @objc private func pressed(_ button: NSButton) {
        if actions.indices.contains(button.tag) { actions[button.tag]() }
    }

    // MARK: - The PDF

    private func makeView() -> PDFView {
        let view = PDFView(frame: bounds)
        view.displayMode = .singlePageContinuous
        // Fits the width, until the owner chooses another size.
        view.autoScales = true
        view.delegate = self
        view.setAccessibilityLabel("PDF")
        // Selecting by dragging and by double click goes on as it was.
        let click = NSClickGestureRecognizer(target: self, action: #selector(doubleClicked))
        click.numberOfClicksRequired = 2
        click.delaysPrimaryMouseButtonEvents = false
        view.addGestureRecognizer(click)
        addSubview(view, positioned: .below, relativeTo: column)
        pdfView = view
        return view
    }

    /// A new PDF of the same project stays at the page, the place on it and the size the old one was at.
    private func load(_ url: URL) {
        // One that can't be read leaves the last.
        guard let document = PDFDocument(url: url), document.pageCount > 0 else { return }
        shownURL = url
        let hadKeyboard = window?.firstResponder === self
        let view = pdfView ?? makeView()
        let wanted = place
        clearMarks()
        // All in one turn, so that the first page is not drawn on the way.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.document = document
        restore = wanted
        if wanted == nil {
            view.autoScales = true
            view.layoutDocumentView()
        }
        goBack()
        CATransaction.commit()
        view.isHidden = false
        if hadKeyboard { window?.makeFirstResponder(view) }
    }

    private func goBack() {
        guard let place = restore, let view = pdfView, let document = view.document, bounds.width > 0 else { return }
        restore = nil
        view.frame = bounds
        if let scale = place.scale { view.scaleFactor = scale } else { view.autoScales = true }
        view.layoutDocumentView()
        if let page = document.page(at: min(place.page, document.pageCount - 1)) {
            view.go(to: PDFDestination(page: page, at: place.point))
        }
    }

    // MARK: - Jumps

    /// Of the PDF that is shown: read at the first jump, off the main thread, and kept for that PDF.
    func syncTeX() async -> SyncTeX? {
        guard let url = job?.shown?.synctex else { return nil }
        if let index, index.url == url { return index.sync }
        guard let sync = (try? await offMain { SyncTeX(try Data(contentsOf: url)) }) ?? nil else { return nil }
        index = (url, sync)
        return sync
    }

    /// Goes to the places and highlights them for a second. Nothing moves or fades, so Reduce Motion has nothing to stop.
    func mark(_ places: [SyncTeX.Place]) -> Bool {
        guard let view = pdfView, let document = view.document,
              let first = places.first, let page = document.page(at: first.page) else { return false }
        clearMarks()
        func rect(_ place: SyncTeX.Place, on page: PDFPage) -> CGRect {
            let box = page.bounds(for: .mediaBox)
            return CGRect(x: box.minX + place.rect.minX, y: box.maxY - place.rect.maxY,
                          width: max(place.rect.width, 4), height: max(place.rect.height, 8))
        }
        marks = places.compactMap { place in
            guard let page = document.page(at: place.page) else { return nil }
            let mark = PDFAnnotation(bounds: rect(place, on: page), forType: .highlight, withProperties: nil)
            mark.color = .findHighlightColor
            page.addAnnotation(mark)
            return mark
        }
        // With room around, so that it is not at the very edge.
        view.go(to: rect(first, on: page).insetBy(dx: 0, dy: -80), on: page)
        unmark = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.clearMarks() }
        }
        return true
    }

    private func clearMarks() {
        unmark?.cancel()
        marks.forEach { $0.page?.removeAnnotation($0) }
        marks = []
    }

    @objc private func doubleClicked(_ click: NSClickGestureRecognizer) {
        if let view = pdfView { point(at: click.location(in: view)) }
    }

    /// A point of the PDF view, as a double click there means it.
    func point(at place: NSPoint) {
        guard let view = pdfView, let document = view.document, let page = view.page(for: place, nearest: false) else { return }
        let here = view.convert(place, to: page), box = page.bounds(for: .mediaBox)
        onPoint(document.index(for: page), CGPoint(x: here.x - box.minX, y: box.maxY - here.y))
    }

    // MARK: - What a PDF asks for

    /// The web and mail. A document is not to open files or start programs.
    static func opens(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        if Self.opens(url) { openLink(url) }
    }

    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) {}
    func pdfViewPerformPrint(_ sender: PDFView) {}
    func pdfViewPerformFind(_ sender: PDFView) {}
}

/// Between the text and the PDF: dragged, or moved with the arrow keys.
@MainActor final class TextDivider: NSView {
    /// This far to the right, or to the left if negative.
    var onMove: (CGFloat) -> Void = { _ in }
    private static let step: CGFloat = 20
    private var dragged: CGFloat?
    private weak var before: NSResponder?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Divider between the text and the PDF")
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { bounds.fill() }

    func move(by distance: CGFloat) { onMove(distance) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: (bounds.width - hairline) / 2, y: 0, width: hairline, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) {
        dragged = nil
        before = window?.firstResponder
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        dragged = event.locationInWindow.x
        guard let superview else { return }
        move(by: superview.convert(event.locationInWindow, from: nil).x - frame.midX)
    }

    /// After a drag the keyboard goes back to where it was. A click alone keeps it here, for the arrows.
    override func mouseUp(with event: NSEvent) {
        if dragged != nil { window?.makeFirstResponder(before) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow: move(by: -Self.step)
        case .rightArrow: move(by: Self.step)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityPerformIncrement() -> Bool {
        move(by: Self.step)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        move(by: -Self.step)
        return true
    }
}
