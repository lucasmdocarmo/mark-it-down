import AppKit
import MarkITDownCore

/// The whole app on folders of its own, with answers prepared for whatever it asks. Nothing reaches the Finder, the
/// clipboard or another app.
@MainActor final class TestDesk {
    let base: URL, docs: FileID, work: FileID
    let documents: DocumentController
    private(set) var app: AppController!

    /// What the app asked. The prepared answers are used up one by one; without one it is Cancel.
    private(set) var questions: [[String]] = []
    /// More than one at a time could end up on a window that is about to go, and wait there for good.
    private(set) var mostQuestionsAtOnce = 0
    private var openQuestions = 0
    var answers: [UnsavedQuestion.Answer] = []
    /// Happens while a question is open.
    var meanwhile: () async -> Void = {}
    /// What went out, such as "finder tool.dmg".
    private(set) var sent: [String] = []
    private(set) var front: NSWindow?
    /// Typed one by one when a new file or a saved folder needs a name. Without one it is Cancel.
    var names: [String] = []
    /// The answer to a document that wants something from outside its folder.
    var allows = false
    /// Where the save panel of an export is answered with. Nil closes it.
    var place: URL?
    /// The folder picked in the dialog. Nil closes it.
    var picked: URL?

    /// Most of what is tested needs typing, so Markdown opens as plain text unless told otherwise.
    init(in support: URL, name: String, pageTimeout: Duration = .seconds(10), markdownOpensIn: ViewMode = .contents) throws {
        base = FileID(support).url.appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in ["docs/guides", "work"] {
            try FileManager.default.createDirectory(at: base.appending(path: folder), withIntermediateDirectories: true)
        }
        docs = FileID(base.appending(path: "docs"))
        work = FileID(base.appending(path: "work"))
        documents = DocumentController(recovery: RecoveryStore(directory: base.appending(path: "recovery")))
        try write("# Local environment\n\nRuns everything on your machine.\n", to: "docs/README.md")
        try write("Plain text files open too.\n", to: "docs/notes.txt")
        try write("# Setup\n\nRun the installer first.\n", to: "docs/guides/setup.md")
        try write("# Docker\n\nStart the containers.\n", to: "docs/guides/docker.md")
        try write("# Ports\n\n1433 and 27017\n", to: "docs/guides/ports.md")
        try write("# Plan\n\nOne, two, three.\n", to: "work/plan.md")
        var session = AppSession()
        session.preferences.markdownOpensIn = markdownOpensIn
        app = AppController(session: session, documents: documents, outside: Outside(
            openInDefaultApp: { [unowned self] in sent.append("open \($0.lastPathComponent)") },
            openLink: { [unowned self] in sent.append("link \($0.absoluteString)") },
            showInFinder: { [unowned self] in sent.append("finder \($0.lastPathComponent)") },
            copy: { [unowned self] in sent.append("copy \($0)") },
            bringForward: { [unowned self] window in
                front = window
                // Not `makeKey`: the keyboard is the owner's.
                window.orderFrontRegardless()
            },
            chooseFolder: { [unowned self] _, chosen in if let picked { chosen(picked) } },
            ask: { [unowned self] question, _ in
                questions.append(question.files.map(\.url.lastPathComponent))
                openQuestions += 1
                defer { openQuestions -= 1 }
                mostQuestionsAtOnce = max(mostQuestionsAtOnce, openQuestions)
                await meanwhile()
                return answers.isEmpty ? .cancel : answers.removeFirst()
            },
            allow: { [unowned self] place, _ in
                sent.append("allow \(place.lastPathComponent)")
                return allows
            },
            nameFile: { [unowned self] folder, name, problem, _ in
                sent.append("name in \(folder.lastPathComponent): \(name)" + (problem.map { " | \($0)" } ?? ""))
                return names.isEmpty ? nil : names.removeFirst()
            },
            tell: { [unowned self] message, _ in sent.append("tell \(message)") },
            nameFolder: { [unowned self] now, _ in
                sent.append("name folder \(now)")
                return names.isEmpty ? nil : names.removeFirst()
            },
            savePDF: { [unowned self] name, note, _ in
                sent.append("save \(name)" + (note.map { ": \($0)" } ?? ""))
                return place
            },
            chooseMain: { [unowned self] _, _ in picked },
            nameProject: { [unowned self] _, _, _, _, _ in names.isEmpty ? nil : names.removeFirst() },
            chooseProject: { _, _ in nil }), pageTimeout: pageTimeout)
        app.texPlace = (base.appending(path: "support", directoryHint: .isDirectory), nil)
    }

    /// Closes what is left without a question and removes what `init` made.
    func close() async {
        app.tex?.stopAll()
        for file in documents.unsaved() { _ = try? await documents.close(file, unsaved: .discard) }
        for id in Array(app.windows.keys) { await app.closeWindow(id) }
        app.closeStart()
        try? FileManager.default.removeItem(at: base)
    }

    func file(_ path: String) -> FileID { FileID(base.appending(path: path)) }
    func write(_ text: String, to path: String) throws { try Data(text.utf8).write(to: base.appending(path: path)) }
    func onDisk(_ path: String) -> String { (try? String(contentsOf: base.appending(path: path), encoding: .utf8)) ?? "" }

    func takeQuestions() -> [[String]] {
        defer { questions = [] }
        return questions
    }

    func takeSent() -> [String] {
        defer { sent = [] }
        return sent
    }

    func window(_ folder: FileID? = nil, frame: NSRect? = nil) -> WindowController {
        let id = app.newWindow(folder: folder ?? docs, frame: frame)
        return app.windows[id]!
    }

    /// Waits for a condition, never for a time.
    func until(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }

    /// Until nothing is being closed, and no answer is waited for, in this window.
    func calm(_ window: WindowController) async -> Bool { await until { !self.app.isClosing(window.id) } }

    // MARK: What the owner does

    func open(_ path: String, in window: WindowController, permanent: Bool = true) async {
        window.sidebar(window.sidebar, open: file(path), isText: true, permanent: permanent)
        _ = await until { window.fileInPage == self.file(path) }
    }

    /// Types at the cursor of the shown file. Waits until the app knows, unless the next step must not.
    func type(_ text: String, in window: WindowController, wait: Bool = true) async {
        window.window?.makeFirstResponder(window.web)
        insert(text, in: window)
        guard wait, let file = window.activeFile else { return }
        _ = await until { !self.documents.unsaved(in: [file]).isEmpty }
    }

    func insert(_ text: String, in window: WindowController) {
        (window.web as Any as! any NSTextInputClient)
            .insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Clicks a button of the bar above the text.
    func answerBar(_ title: String, in window: WindowController) {
        func buttons(_ view: NSView) -> [NSButton] { view.subviews.flatMap { [$0 as? NSButton].compactMap(\.self) + buttons($0) } }
        window.page.bar.map(buttons)?.first { $0.title == title }?.performClick(nil)
    }

    /// Sends a signal to this window's own page, and to nothing else.
    func signalPage(of window: WindowController, _ signal: Int32) -> Bool {
        guard let process = window.web.value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 else { return false }
        return kill(process, signal) == 0
    }

    func text(_ path: String, in window: WindowController) async -> String {
        (try? await window.bridge.text(file(path))) ?? "not open"
    }

    /// The names in each tab, and a star at the active one.
    func tabs(_ window: WindowController) -> [String] {
        guard let state = app.state(window.id), let strip = state.workspaces[state.current]?.strip else { return ["no window"] }
        return strip.items.map { item in
            item.files.map(\.url.lastPathComponent).joined(separator: "+") + (item.id == strip.active ? "*" : "")
        }
    }

    func tab(_ path: String, in window: WindowController) -> UUID {
        window.bar.strip.items.first { $0.files.contains(file(path)) }?.id ?? UUID()
    }

    private var quitAnswer: Bool?
    private var hasQuit = false

    /// AppKit waits for the answer in a run loop of its own, which an event starts and not a task like the suite's. Nil if
    /// no answer came.
    func quitAsAppKit() async -> Bool? {
        (quitAnswer, hasQuit) = (nil, false)
        RunLoop.main.perform { [self] in
            MainActor.assumeIsolated {
                Task { quitAnswer = await app.mayQuit() }
                let deadline = Date(timeIntervalSinceNow: 5)
                while quitAnswer == nil, Date() < deadline {
                    RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.02))
                }
                hasQuit = true
            }
        }
        _ = await until(8) { self.hasQuit }
        return quitAnswer
    }

    // MARK: Pictures

    /// The window with its page and its pile's list, drawn by the views and WebKit. Nothing on the screen is captured.
    func picture(_ controller: WindowController) async throws -> NSBitmapImageRep {
        let window = controller.window!, frame = window.contentView!.superview!
        window.displayIfNeeded()
        var pages: [(NSImage, NSRect)] = []
        for web in controller.panes.panes.map(\.web) where !web.isHidden {
            pages.append((try await web.takeSnapshot(configuration: nil), web.convert(web.bounds, to: nil)))
        }
        let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(frame.bounds.width) * 2, pixelsHigh: Int(frame.bounds.height) * 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = frame.bounds.size
        frame.cacheDisplay(in: frame.bounds, to: image)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        for (page, place) in pages { page.draw(in: place) }
        if controller.container.mode.sidebar == .overlay {
            controller.sidebar.picture.draw(in: controller.sidebar.convert(controller.sidebar.bounds, to: nil))
        }
        for list in window.childWindows ?? [] {
            list.contentView?.picture.draw(in: window.convertFromScreen(list.frame))
        }
        NSGraphicsContext.restoreGraphicsState()
        return image
    }
}
