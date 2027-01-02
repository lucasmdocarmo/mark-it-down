import AppKit
import MarkITDownCore
import PDFKit
import Synchronization

extension SelfTestSuite {
    /// The PDF beside the text, on projects made in the support folder.
    static let latex = SelfTestSuite(name: "latex", timeout: 100) { context in
        let desk = try TestDesk(in: context.supportDirectory, name: "latex")
        // The app lives until it ends, and its pages count on that. Nothing here is removed.
        keptDesk = desk
        // The newest checks first: a run with little time keeps them.
        if hasTeX {
            try await checkWriting(context)
        } else {
            context.check("templates, outline, completion, colors and hover (skipped: no TeX Live)", true)
        }
        try await checkTectonic(context)
        try makeProjects(desk)
        try await checkPDFSide(context, desk)
        try await checkQuestions(context, desk)
        try await checkClosingPane(context, desk)
        if hasTeX {
            try await checkProblems(context, desk)
            try await checkBibliography(context, desk)
        } else {
            context.check("errors, jumps, commands, Export and BibTeX (skipped: no TeX Live)", true)
        }
        desk.app.tex?.stopAll()
    }
}

@MainActor private var keptDesk: TestDesk?
@MainActor private var keptOtherDesks: [TestDesk] = []

/// How often something was asked of the network, which is never to happen.
private final class Fetches: Sendable {
    let count = Mutex(0)
}

/// A report made from its template, compiled once, and then written in.
@MainActor private func checkWriting(_ context: SelfTestContext) async throws {
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { context.check(name, ok, detail) }
    let desk = try TestDesk(in: context.supportDirectory, name: "writing")
    keptOtherDesks.append(desk)
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    await desk.open("docs/README.md", in: window)

    let main = desk.file("docs/thesis/main.tex"), method = desk.file("docs/thesis/chapters/method.tex")
    desk.names = ["thesis"]
    desk.app.newFromTemplate("Report", in: window.id)
    let isMade = await desk.until { window.fileInPage == main }
    _ = await desk.until(12) { window.texJob?.last != nil && window.texJob?.phase == .idle }
    let pdf = words(window.page.side), summary = window.page.problems.summary.title
    // "Chapter 2" is read from the .aux file of an \include'd chapter, in a folder of its own.
    check("a report made from its template compiles, chapters and all",
          isMade && !summary.hasPrefix("✕") && pdf.contains("Chapter 2 says"),
          "\(isMade) \(summary) \(window.texJob?.last?.problems.map(\.message) ?? [])")

    let outline = window.sidebar.outline
    let isListed = await desk.until(3) { outline.headings.map(\.text) == ["Introduction", "Method"] }
    // From here on nothing typed is compiled.
    desk.app.change { $0.texProjects[main, default: TeXSettings()].trigger = .byHand }
    if isListed { outline.choose(1) }
    let isThere = await desk.until(3) { window.fileInPage == method }
    // Opening the other file may empty the list for a moment.
    let staysListed = await desk.until(3) { outline.headings.map(\.text) == ["Introduction", "Method"] }
    check("the outline shows another chapter's section, and a click goes there", isListed && isThere && staysListed,
          "\(outline.headings.map(\.text)) \(window.activeFile?.url.lastPathComponent ?? "")")
    guard isThere else { return desk.app.tex?.stopAll() ?? () }

    /// Waits for the page to answer yes.
    func page(_ script: String, _ seconds: Double = 3) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        repeat {
            let answer = try? await window.web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            if answer as? Bool == true { return true }
            try? await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        return false
    }
    check("a command in the text is colored", await page("""
        return [...document.querySelectorAll('.cm-content .tok-macroName')].some(e => e.textContent.startsWith('\\\\'))
        """))

    // The empty line at the end of the chapter.
    try? await Task.sleep(for: .milliseconds(100))
    try? await window.bridge.reveal(method, line: 4)
    await desk.type("$a^2$ ", in: window)
    // A move of the mouse that only the page is told of: the owner's pointer stays where it is.
    let isHovered = await page("""
        const line = [...document.querySelectorAll('.cm-line')].find(l => l.textContent.includes('$a^2$'))
        if (!line) return false
        if (!document.querySelector('.mid-formula-tip') && !window.midHovered) {
            let at = line.textContent.indexOf('a^2'), node
            const texts = document.createTreeWalker(line, NodeFilter.SHOW_TEXT)
            while ((node = texts.nextNode()) && at >= node.length) at -= node.length
            const range = document.createRange()
            range.setStart(node, at); range.setEnd(node, at + 1)
            const box = range.getBoundingClientRect(), x = box.left + box.width / 2, y = box.top + box.height / 2
            document.elementFromPoint(x, y)?.dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: x, clientY: y }))
            window.midHovered = true
        }
        return document.querySelector('.mid-formula-tip .katex') !== null
        """)
    check("the pointer on a formula shows it drawn", isHovered)

    func offered(_ label: String) async -> Bool {
        await page("""
            return document.querySelector('.cm-tooltip-autocomplete li[aria-selected] .cm-completionLabel')
                ?.textContent.endsWith('\(label)') === true
            """)
    }
    desk.insert("\\begin", in: window)
    _ = await offered("begin")
    desk.insert("{", in: window)
    desk.insert("itemiz", in: window)
    let isOffered = await offered("itemize")
    check("typing \\begin{ offers an environment", isOffered)
    // A list just opened takes no Return, so that a fast typist is not surprised.
    try? await Task.sleep(for: .milliseconds(150))
    _ = await page("""
        document.querySelector('.cm-content').dispatchEvent(
            new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true, cancelable: true }))
        return true
        """)
    var text = ""
    for _ in 0..<100 {
        text = (try? await window.bridge.text(method)) ?? ""
        if text.contains("\\begin{itemize}\n\\end{itemize}") { break }
        try? await Task.sleep(for: .milliseconds(20))
    }
    check("Return takes it, and its \\end is on the next line",
          text.contains("\\begin{itemize}\n\\end{itemize}"), String(text.suffix(80)))
    desk.app.tex?.stopAll()
    // Not closed: a window with unsaved text would ask.
}

/// With TeX Live hidden: the question before anything is downloaded, and Tectonic with the trial's filled cache.
@MainActor private func checkTectonic(_ context: SelfTestContext) async throws {
    // The support folder is inside build/, beside the trial.
    var folder = context.supportDirectory
    while folder.pathComponents.count > 1, folder.lastPathComponent != "build" { folder.deleteLastPathComponent() }
    let trial = URL(filePath: FileID(folder.appending(path: "tectonic")).path, directoryHint: .isDirectory)
    // The built app's own program, which is the one to check.
    guard let tectonic = Tectonic.find(), FileManager.default.fileExists(atPath: trial.appending(path: "trial/cache").path)
    else {
        return context.check("Tectonic (skipped: no program in the app, or no cache in build/tectonic)", true)
    }
    let fetches = Fetches()
    let fetch: TectonicCache.Fetch = { _, _, _ in
        fetches.count.withLock { $0 += 1 }
        throw TectonicCache.Failure.noNetwork
    }
    func opened(_ name: String, cache: URL) async throws -> (TestDesk, WindowController) {
        let desk = try TestDesk(in: context.supportDirectory, name: name)
        keptOtherDesks.append(desk)
        desk.app.texTools = TeXTools(findLive: { nil }, tectonic: tectonic,
                                     cache: TectonicCache(folder: cache, fetch: fetch))
        try desk.write("\\documentclass{article}\n\\begin{document}\nHello.\n\\end{document}\n", to: "docs/one.tex")
        let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
        window.container.reducesMotion = { true }
        await desk.open("docs/one.tex", in: window)
        return (desk, window)
    }

    let (asking, first) = try await opened("asked", cache: context.supportDirectory.appending(path: "no-packages"))
    let isAsked = await asking.until(10) { first.page.side?.buttons.map(\.title) == ["Allow Downloads", "Not Now"] }
    context.check("without TeX Live and not asked, the question is put",
                  isAsked && first.page.side?.text?.contains("relay.fullyjustified.net") == true,
                  first.page.side?.text ?? "")
    first.page.side?.buttons.last?.performClick(nil)
    let isRefused = await asking.until { first.page.side?.buttons.map(\.title) == ["Allow Downloads"] }
    context.check("after Not Now it says that it can't be used without",
                  isRefused && asking.app.session.preferences.tectonicMayDownload == false, first.page.side?.text ?? "")
    asking.app.tex?.stopAll()

    let (filled, second) = try await opened("filled", cache: trial.appending(path: "trial/cache"))
    let came = await filled.until(30) { second.texJob?.last != nil && second.texJob?.phase == .idle }
    let status = second.page.problems.status.stringValue
    context.check("Tectonic makes the PDF and the bar names it",
                  came && second.page.side?.pdfView?.document != nil && status.hasPrefix("Tectonic · "),
                  "\(status) \(second.page.side?.text ?? "")")
    filled.app.tex?.stopAll()
    context.check("and nothing was asked of the network", fetches.count.withLock { $0 } == 0)
}

/// Four pages, so that there is a place to keep.
private let paper = """
    \\documentclass{article}
    \\begin{document}
    \\input{chapter}
    \\newpage Two \\newpage Three \\newpage Four
    \\end{document}

    """

@MainActor private func makeProjects(_ desk: TestDesk) throws {
    for folder in ["docs/paper", "docs/two"] {
        try FileManager.default.createDirectory(at: desk.file(folder).url, withIntermediateDirectories: true)
    }
    try desk.write(paper, to: "docs/paper/main.tex")
    try desk.write("The first page.\n", to: "docs/paper/chapter.tex")
    try desk.write("@book{a, title={A}}\n", to: "docs/paper/refs.bib")
    let two = "\\documentclass{article}\\begin{document}\\input{shared}\\end{document}\n"
    try desk.write(two, to: "docs/two/a.tex")
    // Slow enough to be still at it when its pane is closed.
    try desk.write("\\newcount\\n\\loop\\advance\\n1 \\ifnum\\n<1500000\\repeat " + two, to: "docs/two/b.tex")
    try desk.write("Shared.\n", to: "docs/two/shared.tex")
    try desk.write(two, to: "outside.tex")
    try desk.write("% !TeX root = ../../outside.tex\n", to: "docs/two/above.tex")
}

private let hasTeX = TeXLive.find() != nil

@MainActor private func pdfViews(in window: WindowController) -> Int {
    func count(_ view: NSView) -> Int { (view is PDFView ? 1 : 0) + view.subviews.map(count).reduce(0, +) }
    return count(window.window!.contentView!)
}

/// The text a page of the PDF that is shown has, without line breaks.
@MainActor private func words(_ side: PDFSide?) -> String {
    (side?.pdfView?.document?.string ?? "").replacingOccurrences(of: "\n", with: " ")
}

@MainActor private func resize(_ window: WindowController, to width: CGFloat) {
    var frame = window.window!.frame
    frame.size.width = width
    window.window!.setFrame(frame, display: true)
    window.window!.layoutIfNeeded()
}

@MainActor private func checkPDFSide(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    let page = window.page, header = page.header
    let main = desk.file("docs/paper/main.tex"), chapter = desk.file("docs/paper/chapter.tex")
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { context.check(name, ok, detail) }
    func layOut() { window.window?.layoutIfNeeded() }
    func told(_ file: FileID) async -> ViewMode? { try? await window.bridge.view(file).mode }

    await desk.open("docs/README.md", in: window)
    layOut()
    check("no PDFKit view exists before a .tex file is shown",
          page.side == nil && pdfViews(in: window) == 0 && desk.app.tex == nil && header.beside.isHidden
              && header.preview.title == "Preview")
    let markdownWeb = page.subviews.first { $0 === window.web }?.frame

    await desk.open("docs/paper/main.tex", in: window)
    layOut()
    check("a .tex file opens side by side in a wide pane",
          page.shownMode == .side && window.mode(of: main) == .side && header.mode == .side && page.side?.isHidden == false
              && !window.web.isHidden && (page.side?.frame.width ?? 0) >= 240 && window.web.frame.width >= 240
              && window.web.frame.maxX < (page.side?.frame.minX ?? 0),
          "\(window.web.frame) \(page.side?.frame ?? .zero)")
    let titles = [header.contents, header.beside, header.preview].map(\.title)
    check("the header says Contents, Side by Side, PDF",
          titles == ["Contents", "Side by Side", "PDF"] && !header.beside.isHidden && header.beside.isOn
              && header.contents.frame.maxX < header.beside.frame.minX && header.beside.frame.maxX < header.preview.frame.minX
              && header.accessibilityRole() == .radioGroup && header.beside.accessibilityRole() == .radioButton
              && page.divider.accessibilityLabel()?.isEmpty == false,
          "\(titles)")

    resize(window, to: 700)
    check("in a narrow one, as Contents, without the middle choice",
          page.bounds.width < 640 && page.shownMode == .contents && header.mode == .contents && header.beside.isHidden
              && page.side?.isHidden == true && window.mode(of: main) == .side && window.web.frame.width == page.bounds.width,
          "\(page.bounds.width) \(window.mode(of: main))")
    resize(window, to: 1200)

    let side = page.side!
    if hasTeX {
        let came = await desk.until(20) { side.pdfView?.document?.pageCount == 4 }
        check("the PDF comes", came && side.pdfView?.isHidden == false && side.pdfView?.autoScales == true,
              side.text ?? "")
    } else {
        check("the PDF comes (skipped: no TeX Live)", true)
        check("without TeX Live the PDF side says so", await desk.until(10) { side.text?.contains("TeX Live") == true },
              side.text ?? "")
    }

    // Side by side the page is told Contents, and for the PDF alone too.
    var heard = [await told(main)]
    window.setMode(.preview)
    _ = await desk.until { window.web.isHidden }
    heard.append(await told(main))
    layOut()
    let isPDF = page.shownMode == .preview && window.web.isHidden && side.frame.width == page.bounds.width
        && window.mode(of: main) == .preview && !window.canType
    window.findText(nil)
    layOut()
    let isFound = page.shownMode == .side && page.showsFinder && !window.web.isHidden
    window.setMode(.preview)
    layOut()
    check("asking for Find at the PDF goes to the text", isFound && !page.showsFinder, "\(isFound) \(page.showsFinder)")
    window.setMode(.side)
    try? await Task.sleep(for: .milliseconds(100))
    heard.append(await told(main))
    check("the page is never told of a mode it doesn't know",
          isPDF && heard.allSatisfy { $0 == .contents } && window.mode(of: main) == .side,
          "\(heard) \(window.mode(of: main)) \(isPDF)")

    var views: [ViewMode] = []
    func toggle() { window.toggleMode(nil); views.append(window.mode(of: main)) }
    window.setMode(.preview)
    toggle()
    toggle()
    window.setMode(.side)
    toggle()
    toggle()
    check("⌘/ goes to the view used last", views == [.contents, .preview, .contents, .side], "\(views)")

    let before = window.web.frame.width
    page.divider.move(by: 100)
    layOut()
    let moved = window.web.frame.width, share = desk.app.session.texDivider
    _ = page.divider.accessibilityPerformDecrement()
    layOut()
    let smaller = window.web.frame.width
    page.divider.move(by: -5000)
    layOut()
    let least = window.web.frame.width
    page.divider.move(by: 5000)
    layOut()
    let most = side.frame.width
    page.divider.move(by: moved - window.web.frame.width)

    if hasTeX, let view = side.pdfView, let document = view.document {
        view.autoScales = false
        view.scaleFactor = 1.5
        view.go(to: document.page(at: 2)!)
        layOut()
        func place() -> (Int, CGFloat) {
            guard let here = view.currentDestination, let page = here.page else { return (-1, 0) }
            return (view.document?.index(for: page) ?? -1, here.point.y)
        }
        let old = place(), job = window.texJob
        await desk.open("docs/paper/chapter.tex", in: window)
        _ = await desk.until { window.texJob != nil }
        try? await Task.sleep(for: .milliseconds(100))
        check("another chapter keeps the same PDF view",
              page.side === side && side.pdfView === view && view.document === document && window.texJob === job
                  && page.shownMode == .side)

        await desk.type("typed ", in: window)
        let changed = await desk.until(20) { view.document !== document }
        check("typing changes the PDF", changed && words(side).contains("typed"), words(side))
        let now = place()
        check("page, place and zoom stay with a new PDF",
              now.0 == old.0 && old.0 == 2 && abs(now.1 - old.1) < 2 && view.scaleFactor == 1.5 && !view.autoScales
                  && side.pdfView === view,
              "\(old) \(now) \(view.scaleFactor)")

        await desk.open("docs/paper/refs.bib", in: window)
        layOut()
        check("so does the .bib", page.side === side && side.pdfView === view && window.texJob === job
            && page.shownMode == .side && !header.beside.isHidden && header.preview.title == "PDF")
    } else {
        for name in ["another chapter keeps the same PDF view", "typing changes the PDF",
                     "page, place and zoom stay with a new PDF", "so does the .bib"] {
            check("\(name) (skipped: no TeX Live)", true)
        }
    }

    await desk.open("docs/README.md", in: window)
    layOut()
    check("a Markdown file takes it away",
          page.side == nil && window.texJob == nil && pdfViews(in: window) == 0 && header.beside.isHidden
              && header.preview.title == "Preview" && page.divider.isHidden && window.web.frame == markdownWeb,
          "\(window.web.frame) \(markdownWeb ?? .zero)")

    await desk.open("docs/paper/main.tex", in: window)
    layOut()
    if hasTeX {
        // At once, and not after a compile: the job keeps the PDF, and the pane where it was looked at.
        _ = await desk.until { window.page.side?.pdfView?.document != nil }
        window.window?.layoutIfNeeded()
        func where_() -> (Int, CGFloat, Bool) {
            guard let view = window.page.side?.pdfView, let page = view.currentDestination?.page else { return (-1, 0, true) }
            return (view.document?.index(for: page) ?? -1, view.scaleFactor, view.autoScales)
        }
        let back = where_(), text = window.page.side?.text
        check("back from Markdown, the PDF is there at once, at its page and zoom",
              back == (2, 1.5, false) && text == nil, "\(back) \(text ?? "")")
        // And one that fits the width does so again.
        window.page.side?.pdfView?.autoScales = true
        window.window?.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        let fit = where_()
        await desk.open("docs/README.md", in: window)
        await desk.open("docs/paper/main.tex", in: window)
        _ = await desk.until { window.page.side?.pdfView?.document != nil }
        window.window?.layoutIfNeeded()
        let again = where_()
        check("fit to the width stays so, at its page", again.2 && again.0 == fit.0 && abs(again.1 - fit.1) < 0.01,
              "\(fit) \(again)")
        _ = await desk.until(20) { window.texJob?.phase == .idle }
    } else {
        check("back from Markdown, the PDF is there at once (skipped: no TeX Live)", true)
        check("fit to the width stays so, at its page (skipped: no TeX Live)", true)
    }
    check("the divider's place is kept",
          moved == before + 100 && smaller < moved && least == 240 && most == 240 && share > 0.5
              && window.web.frame.width == moved,
          "\(before) \(moved) \(smaller) \(least) \(most) \(share) \(window.web.frame.width)")

    // The answer about the .tex file is still on its way when the owner is at another one.
    await desk.open("docs/README.md", in: window)
    desk.app.open(chapter, permanent: true, in: window.id)
    desk.app.open(desk.file("docs/README.md"), permanent: true, in: window.id)
    try? await Task.sleep(for: .milliseconds(300))
    check("an answer for a file left behind is not shown", page.side == nil && window.texJob == nil)

    check("only links to the web and to mail open",
          ["http://a.b", "https://a.b", "mailto:a@b.c"].allSatisfy { PDFSide.opens(URL(string: $0)!) }
              && !["file:///etc/passwd", "javascript:alert(1)", "ftp://a.b", "tel:1", "other.pdf"]
              .contains { PDFSide.opens(URL(string: $0)!) })
    await desk.app.closeWindow(window.id)
}

/// What stands in place of a PDF when the app has to ask.
@MainActor private func checkQuestions(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    await desk.open("docs/two/above.tex", in: window)
    var isThere = await desk.until { window.page.side?.buttons.first?.title == "Include the Folder Above" }
    context.check("a main file above the folder is asked about", isThere && window.texJob == nil,
                  window.page.side?.text ?? "")

    await desk.open("docs/two/shared.tex", in: window)
    isThere = await desk.until { window.page.side?.buttons.map(\.title) == ["two/a.tex", "two/b.tex"] }
    context.check("several main files get a button each", isThere && window.texJob == nil, window.page.side?.text ?? "")
    window.page.side?.buttons.first?.performClick(nil)
    let isChosen = await desk.until { window.texJob?.project.main == desk.file("docs/two/a.tex") }
    context.check("and the choice is kept",
                  isChosen && desk.app.session.texMains[desk.file("docs/two/shared.tex")] == desk.file("docs/two/a.tex"))
    await desk.app.closeWindow(window.id)
}

@MainActor private func checkClosingPane(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    await desk.open("docs/README.md", in: left)
    desk.app.split(left.id, into: 2)
    weak var pane: WindowController?
    weak var side: PDFSide?
    weak var job: TeXJob?
    // In a scope of its own, so that nothing here holds the pane.
    do {
        let right = left.panes.panes[1]
        // One that no other check had in a tab, which the folder would bring back in the first pane.
        await desk.open("docs/two/b.tex", in: right)
        left.window?.layoutIfNeeded()
        // Closed while TeX is at it, not before or after.
        if hasTeX {
            _ = await desk.until { if case .running? = right.texJob?.phase { true } else { false } }
        } else {
            _ = await desk.until { right.texJob != nil }
        }
        (pane, side, job) = (right, right.page.side, right.texJob)
    }
    let wasThere = side != nil && job != nil
    var isRunning = false
    if case .running? = job?.phase { isRunning = true }
    if let id = pane?.id { await desk.app.join(id) }
    let isGone = await desk.until(10) { pane == nil && side == nil && job == nil }
    context.check("a pane closed during a compile leaves nothing behind", wasThere && isGone && (isRunning || !hasTeX),
                  "there \(wasThere), running \(isRunning), pane \(pane != nil), side \(side != nil), job \(job != nil)")
    await desk.app.closeWindow(left.id)
    desk.app.closeStart()
}

/// Errors, jumps between text and PDF, the commands and Export.
@MainActor private func checkProblems(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { context.check(name, ok, detail) }
    try FileManager.default.createDirectory(at: desk.file("docs/errors").url, withIntermediateDirectories: true)
    try desk.write("""
        \\documentclass{article}
        \\begin{document}
        Opening words.

        \\input{chapter}
        \\end{document}

        """, to: "docs/errors/main.tex")
    try desk.write("The chapter starts here.\n\nA second paragraph with other text.\n", to: "docs/errors/chapter.tex")
    try desk.write("Shared words.\n", to: "docs/shared.tex")
    let main = desk.file("docs/errors/main.tex"), chapter = desk.file("docs/errors/chapter.tex")

    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    await desk.open("docs/errors/main.tex", in: window)
    let page = window.page, bar = page.problems
    _ = await desk.until(20) { page.side?.pdfView?.document != nil && window.texJob?.phase == .idle }
    guard let side = page.side, let job = window.texJob, let view = side.pdfView, view.document != nil else {
        return check("the PDF of the project with errors comes", false, page.side?.text ?? "")
    }
    window.window?.layoutIfNeeded()
    check("the engine and the time are shown",
          bar.status.stringValue.wholeMatch(of: /pdfLaTeX · \d+\.\d s/) != nil && bar.summary.title == "✓ No problems"
              && bar.frame.height == ProblemBar.height && bar.frame.maxY == page.bounds.height
              && window.web.frame.maxY == bar.frame.minY && bar.frame.width == window.web.frame.width,
          "\(bar.status.stringValue) \(bar.summary.title) \(bar.frame)")

    /// The cursor's line, from 0, in the file in front.
    func line(_ file: FileID) async -> Int? {
        guard window.activeFile == file, window.fileInPage == file, let place = try? await window.bridge.view(file),
              let text = try? await window.bridge.text(file) else { return nil }
        return SyncTeX.line(at: place.head, in: text)
    }
    func arrives(_ file: FileID, _ wanted: Int) async -> Bool {
        for _ in 0..<150 {
            if await line(file) == wanted { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
    func put(_ text: String, at number: Int, of file: FileID) async {
        desk.app.open(file, permanent: true, in: window.id)
        _ = await desk.until { window.fileInPage == file }
        try? await window.bridge.reveal(file, line: number)
        await desk.type(text, in: window, wait: false)
        // A compile takes the app's copy of the text, which has to have this before one is asked for.
        _ = try? await window.bridge.flush(file)
    }
    func undo(_ file: FileID) async {
        desk.app.open(file, permanent: true, in: window.id)
        _ = await desk.until { window.fileInPage == file }
        try? await window.bridge.command("undo")
        _ = try? await window.bridge.flush(file)
    }
    func errors() -> [TeXProblem] { job.last?.problems.filter { $0.kind == .error } ?? [] }
    func settled(_ condition: () -> Bool) async -> Bool { await desk.until(6) { job.phase == .idle && condition() } }

    /// With MARKITDOWN_PICTURES set, the window as it draws itself, light and dark, to be looked at. No check.
    func picture(_ name: String) async {
        guard ProcessInfo.processInfo.environment["MARKITDOWN_PICTURES"] != nil else { return }
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.window?.appearance = NSAppearance(named: appearance)
            window.window?.layoutIfNeeded()
            // The views' own drawing: the page and the PDF stay blank, and so cover nothing of the list.
            let frame = window.window!.contentView!.superview!
            let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)!
            frame.cacheDisplay(in: frame.bounds, to: image)
            let png = image.representation(using: .png, properties: [:])
            try? png?.write(to: context.supportDirectory.appending(path: "\(name)-\(look).png"))
        }
        window.window?.appearance = nil
    }

    let good = view.document
    await put("\\badinchapter\n", at: 2, of: chapter)
    await put("\\badinmain \\ref{nope}\n", at: 3, of: main)
    let failed = await settled { errors().count == 2 }
    let warnings = job.last?.problems.filter { $0.kind == .warning }.count ?? 0
    check("the bar counts errors and warnings",
          failed && warnings > 0
              && bar.summary.title == "✕ 2 errors  ⚠ \(warnings) \(warnings == 1 ? "warning" : "warnings")",
          "\(bar.summary.title) \(errors().map(\.message))")
    check("with an error the last good PDF stays and is called old",
          job.isOld && view.document === good && !view.isHidden && !side.old.isHidden)

    bar.toggle()
    window.window?.layoutIfNeeded()
    let open = bar.frame.height
    let spoken = bar.rows.compactMap { $0.accessibilityLabel() }
    func row(_ file: String) -> ProblemRow? { bar.rows.first { $0.words[0].hasPrefix("Error · \(file), line") } }
    let listed = row("main.tex") != nil && row("chapter.tex") != nil && open > ProblemBar.height
        && open <= ProblemBar.height + page.bounds.height * 0.4 && spoken.count == bar.rows.count
        && spoken.contains { $0.hasPrefix("Error · ") && $0.contains("TeX does not know") }
    await picture("errors")
    _ = row("main.tex")?.accessibilityPerformPress()
    let isAtMain = await arrives(main, 3)
    check("a click on an error goes to its line", listed && isAtMain, "\(listed) \(open) \(spoken)")
    _ = row("chapter.tex")?.accessibilityPerformPress()
    check("also in another file", await arrives(chapter, 2), "\(window.activeFile?.url.lastPathComponent ?? "")")
    bar.toggle()

    await undo(chapter)
    await undo(main)
    let mended = await settled { job.last?.problems.isEmpty == true && !job.isOld }
    check("mending it takes that away", mended && side.old.isHidden && bar.summary.title == "✓ No problems",
          "\(bar.summary.title) \(job.last?.problems.map(\.message) ?? [])")

    func spot(_ words: String) -> (PDFPage, CGRect)? {
        guard let selection = view.document?.findString(words, withOptions: []).first, let found = selection.pages.first
        else { return nil }
        return (found, selection.bounds(for: found))
    }
    desk.app.open(chapter, permanent: true, in: window.id)
    _ = await desk.until { window.fileInPage == chapter }
    try? await window.bridge.reveal(chapter, line: 2)
    let menu = NSMenu()
    window.web.addOwnItems(to: menu)
    window.showInPDF(nil)
    let marked = await desk.until { !side.marks.isEmpty }
    let isThere = spot("second paragraph").map { found, box in
        side.marks.contains { $0.page === found && $0.bounds.insetBy(dx: -2, dy: -4).intersects(box) }
    } ?? false
    let isGone = await desk.until(3) { side.marks.isEmpty }
    check("Show in PDF marks the line's place", marked && isThere && isGone && menu.items.map(\.title) == ["Show in PDF"],
          "\(marked) \(isThere) \(isGone) \(menu.items.map(\.title))")

    func doubleClick(_ words: String) {
        guard let (found, box) = spot(words) else { return }
        view.go(to: found)
        window.window?.layoutIfNeeded()
        side.point(at: view.convert(CGPoint(x: box.midX, y: box.midY), from: found))
    }
    doubleClick("Opening")
    check("a double click in the PDF goes to the line", await arrives(main, 2))
    doubleClick("second paragraph")
    check("in an included file, which opens", await arrives(chapter, 2), window.activeFile?.url.lastPathComponent ?? "")

    desk.app.change { $0.texProjects[main, default: TeXSettings()].trigger = .byHand }
    await put("Typed by hand. ", at: 0, of: chapter)
    // The self-test has no menu bar of its own.
    let bars = Menus.main(recents: RecentFolders({ [] }, names: { [:] }), saved: SavedFolders({ [] }, names: { [:] }))
    let latex = bars.items.compactMap(\.submenu).first { $0.title == "LaTeX" }
    let compile = latex?.items.first { $0.title == "Compile" && $0.submenu == nil }
    let isOn = compile.map(window.validateMenuItem) ?? false
    let waits = !words(side).contains("Typed by hand")
    if let compile, let action = compile.action { NSApp.sendAction(action, to: window, from: compile) }
    let came = await settled { words(side).contains("Typed by hand") }
    check("⌘B compiles", isOn && waits && came && compile?.keyEquivalent == "b"
        && compile?.keyEquivalentModifierMask == .command, "\(isOn) \(waits) \(came)")

    await put("\\loop\\iftrue\\repeat\n", at: 0, of: chapter)
    let before = view.document
    job.compile()
    let running = await desk.until { !bar.stop.isHidden }
    bar.stop.performClick(nil)
    let stopped = await settled { job.last?.failure == .stopped }
    check("Stop ends a compile", running && stopped && bar.stop.isHidden && view.document === before
        && bar.note.stringValue == "Compiling was stopped." && bar.noteButtons.map(\.title) == ["Compile"],
          "\(running) \(stopped) \(bar.note.stringValue)")
    await undo(chapter)

    func listing() -> [String] {
        (FileManager.default.enumerator(atPath: desk.file("docs/errors").path)?.allObjects as? [String] ?? []).sorted()
    }
    let files = listing()
    desk.place = desk.file("work/copy.pdf").url
    _ = desk.takeSent()
    // The undone loop has left the PDF behind the text, which is said before the copy is made.
    func isSaid(_ sent: [String]) -> Bool { sent == ["save main.pdf: This PDF is behind the text."] }
    window.exportPDF(nil)
    let copy = desk.file("work/copy.pdf").url
    let written = await desk.until { FileManager.default.fileExists(atPath: copy.path) }
    check("Export PDF writes a copy, and nothing into the project",
          written && isSaid(desk.takeSent()) && listing() == files
              && (try? Data(contentsOf: copy)) == job.shown?.pdf.flatMap { try? Data(contentsOf: $0) },
          "\(written) \(listing())")

    side.pdfViewWillClick(onLink: view, with: URL(filePath: main.path))
    let none = desk.takeSent()
    side.pdfViewWillClick(onLink: view, with: URL(string: "https://example.org")!)
    check("a link to a file in the PDF does nothing", none.isEmpty && desk.takeSent() == ["link https://example.org"])

    // A package that is not there, and a file above the folder.
    await put("\\usepackage{nosuchpackage}\n", at: 1, of: main)
    job.compile()
    _ = await settled { errors().contains { $0.missing == "nosuchpackage.sty" } }
    if !bar.isOpen { bar.toggle() }
    window.window?.layoutIfNeeded()
    await picture("missing")
    bar.rows.flatMap(\.buttons).first { $0.title == "Copy" }?.performClick(nil)
    let copied = desk.takeSent()
    check("a missing package gives its command to copy", copied == ["copy sudo tlmgr install nosuchpackage"],
          "\(copied) \(bar.rows.map(\.words))")
    await undo(main)
    await put("\\input{../shared}\n", at: 3, of: main)
    job.compile()
    _ = await settled { errors().contains { $0.foldersUp == 1 } }
    let widen = bar.rows.flatMap(\.buttons).first { $0.title == "Include the Folder Above" }
    widen?.performClick(nil)
    let wider = await settled { job.project.root.lastPathComponent == "docs" && words(side).contains("Shared words") }
    check("Include the Folder Above finds a file outside the folder",
          widen != nil && wider && desk.app.session.texProjects[main]?.levelsAbove == 1,
          "\(widen != nil) \(wider) \(errors().map(\.message))")

    // One that no other check had in a tab: README is found in a tab elsewhere, and would be shown there.
    await desk.open("docs/guides/setup.md", in: window)
    let choices = latex?.items.filter { $0.action != nil && $0.submenu == nil } ?? []
    let other = NSMenu()
    window.web.addOwnItems(to: other)
    check("the LaTeX menu is off for other files",
          !choices.isEmpty && !choices.contains(where: window.validateMenuItem) && other.items.isEmpty && bar.isHidden,
          "\(choices.filter(window.validateMenuItem).map(\.title)) of \(choices.count), \(other.items.count) "
              + "\(bar.isHidden) \(window.activeFile?.url.lastPathComponent ?? "")")
    await desk.app.closeWindow(window.id)
}

/// An entry that BibTeX has seen before is an error of its own, and TeX finishes the PDF all the same.
@MainActor private func checkBibliography(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    try FileManager.default.createDirectory(at: desk.file("docs/cited").url, withIntermediateDirectories: true)
    try desk.write("""
        \\documentclass{article}
        \\begin{document}
        Cites \\cite{a}.
        \\bibliographystyle{plain}
        \\bibliography{refs}
        \\end{document}

        """, to: "docs/cited/main.tex")
    try desk.write("@book{a, author={Ann Author}, title={Firstly}, publisher={P}, year=2000}\n@book{a, title={B}}\n",
                   to: "docs/cited/refs.bib")
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    await desk.open("docs/cited/main.tex", in: window)
    _ = await desk.until(20) { window.texJob?.last != nil && window.texJob?.phase == .idle }
    let side = window.page.side, summary = window.page.problems.summary.title
    context.check("an error that only BibTeX reports doesn't hold back the finished PDF",
                  summary.hasPrefix("✕") && words(side).contains("Firstly") && side?.old.isHidden == true,
                  "\(summary) \(words(side))")
    await desk.app.closeWindow(window.id)
}
