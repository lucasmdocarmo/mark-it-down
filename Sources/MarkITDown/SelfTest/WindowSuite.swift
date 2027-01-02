import AppKit
import MarkITDownCore
import WebKit

extension SelfTestSuite {
    /// Windows, folders, tabs and documents together, as the owner uses them.
    static let window = SelfTestSuite(name: "window", timeout: 60) { context in
        let parts: [(String, @MainActor (SelfTestContext, TestDesk) async throws -> Void)] = [
            ("start", checkStart), ("tabs", checkTabs), ("closing", checkClosing), ("giving up", checkGivingUp), ("overlaps", checkOverlaps), ("late typing", checkLateTyping),
            ("trouble", checkTrouble),
            ("folders", checkFolders), ("moving", checkMoving), ("quitting", checkQuitting), ("layout", checkLayout), ("keyboard", checkKeyboard),
            ("commands", checkCommands), ("dropping", checkDropping), ("crash", checkCrash), ("together", checkTogether), ("panes", checkPanes), ("relaunch", checkRelaunch), ("pictures", savePictures),
        ]
        // The app lives until it ends, and its pages count on that.
        var desks: [TestDesk] = []
        for (name, run) in parts {
            // Without a choice of the owner it is Preview.
            let desk = ["together", "moving"].contains(name)
                ? try TestDesk(in: context.supportDirectory, name: name, markdownOpensIn: AppSession().preferences.markdownOpensIn)
                : try TestDesk(in: context.supportDirectory, name: name)
            desks.append(desk)
            try await run(context, desk)
            await desk.close()
        }
        context.check("never took the keyboard", !NSApp.isActive && NSApp.keyWindow == nil)
    }

    /// Stops the process of a page for some seconds, and keeps another busy. Not in check.sh: only to be run when the owner agrees.
    static let hanging = SelfTestSuite(name: "hanging") { context in
        // Side by side, as most of it is waiting.
        let stuck = try ["a clean page", "the page itself"].map { try TestDesk(in: context.supportDirectory, name: $0, pageTimeout: .seconds(1)) }
        async let one: Void = checkHangingPage(context, stuck[0], isClean: true)
        async let other: Void = checkHangingPage(context, stuck[1], isClean: false)
        _ = await (one, other)
        for desk in stuck { await desk.close() }

        let editor = TestEditor()
        defer { editor.window.close() }
        try await checkPageEnd(context, editor)
    }
}

// MARK: - Start and tabs

@MainActor private func checkStart(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    desk.app.showWindows()
    let start = desk.app.start
    context.check("without a session the start page shows", desk.front === start?.window && desk.app.windows.isEmpty)
    context.check("the start page has no recents yet", start?.recents.isEmpty == true)
    start?.openButton.performClick(nil)
    context.check("closing the dialog opens nothing", desk.app.windows.isEmpty && desk.app.start != nil)
    desk.picked = desk.base.appending(path: "nowhere")
    start?.openButton.performClick(nil)
    let isTold = await desk.until { !desk.sent.isEmpty }
    context.check("a missing folder is told", isTold && desk.takeSent() == ["tell The folder “nowhere” can’t be found."])
    desk.picked = desk.docs.url
    start?.openButton.performClick(nil)
    let isOpen = await desk.until { desk.app.windows.count == 1 }
    context.check("a folder opens in place of the start page", isOpen && desk.app.start == nil && start?.window?.isVisible == false)
    guard let window = desk.app.windows.values.first else { return }
    context.check("its files are listed", await desk.until { window.sidebar.tree.outline.numberOfRows == 3 })
    context.check("no file is open yet", window.page.header.isHidden && window.page.message.text == "Pick a file in the sidebar.")

    let documents = DocumentController(recovery: RecoveryStore(directory: desk.base.appending(path: "later")))
    let later = AppController(session: desk.app.session, documents: documents, outside: desk.app.outside)
    let page = StartWindowController(app: later)
    context.check("the start page lists recent folders", page.recents.map(\.title) == ["docs"])
}

@MainActor private func checkTabs(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), readme = desk.file("docs/README.md")
    await desk.open("docs/README.md", in: window, permanent: false)
    let text = await desk.text("docs/README.md", in: window)
    context.check("a file shows in the page", text == desk.onDisk("docs/README.md"), text)
    context.check("the tree marks it", window.sidebar.tree.activeFile == readme)
    context.check("the window is named after it", window.window?.title == "README.md")
    context.check("the view switch shows", !window.page.header.isHidden && window.page.message.isHidden)

    await desk.open("docs/notes.txt", in: window, permanent: false)
    context.check("the next click takes the temporary tab's place", desk.tabs(window) == ["notes.txt*"], "\(desk.tabs(window))")
    let old = await desk.text("docs/README.md", in: window)
    context.check("and the file before is closed", old == "not open")
    await desk.open("docs/README.md", in: window)
    await desk.open("docs/notes.txt", in: window)
    context.check("permanent tabs stay", Set(desk.tabs(window)) == ["notes.txt*", "README.md"], "\(desk.tabs(window))")

    await desk.open("docs/guides/setup.md", in: window, permanent: false)
    await desk.type("typed ", in: window)
    await desk.open("docs/guides/docker.md", in: window, permanent: false)
    context.check("typing makes a tab permanent", desk.tabs(window).contains("setup.md"), "\(desk.tabs(window))")
    context.check("nothing was asked", desk.takeQuestions().isEmpty)
    context.check("the window counts as edited", window.window?.isDocumentEdited == true)

    // The last key is still on its way when the next file is clicked.
    await desk.open("docs/guides/ports.md", in: window, permanent: false)
    await desk.type("just ", in: window, wait: false)
    await desk.open("docs/guides/docker.md", in: window, permanent: false)
    let ports = await desk.text("docs/guides/ports.md", in: window)
    context.check("what was typed just before the next click stays", ports.hasPrefix("just ") && desk.takeQuestions().isEmpty,
                  "\(desk.tabs(window)) \(ports)")

    for path in ["docs/notes.txt", "docs/README.md", "docs/guides/setup.md"] {
        window.sidebar(window.sidebar, open: desk.file(path), isText: true, permanent: false)
    }
    let isLast = await desk.until { window.activeFile == desk.file("docs/guides/setup.md") && window.fileInPage == window.activeFile }
    let shown = try await window.web.callAsyncJavaScript(
        "return [...document.querySelectorAll('.cm-content')].map(e => e.textContent).join()", contentWorld: .page)
    context.check("after quick clicks the page has the active file", isLast && (shown as? String)?.contains("Setup") == true,
                  "\(shown ?? "nothing")")
}

// MARK: - Closing

@MainActor private func checkClosing(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), path = "docs/README.md", file = desk.file(path), before = desk.onDisk(path)
    func close() { window.bar.onAction(.close(file)) }
    func isGone() async -> Bool { await desk.until { desk.tabs(window).isEmpty } }
    await desk.open(path, in: window)
    close()
    let isClosed = await isGone()
    context.check("an unchanged tab closes without a question", isClosed && desk.takeQuestions().isEmpty)

    await desk.open(path, in: window)
    // Not waited for: the text is not in the app yet when the tab is closed.
    await desk.type("mine ", in: window, wait: false)
    close()
    context.check("a changed tab asks", await desk.until { desk.questions == [["README.md"]] })
    _ = await desk.calm(window)
    let kept = await desk.text(path, in: window)
    context.check("Cancel leaves tab, text and mark", desk.tabs(window) == ["README.md*"] && kept == "mine " + before
                  && desk.documents.unsaved() == [file] && window.canType && desk.onDisk(path) == before, kept)
    _ = desk.takeQuestions()

    // More text arrives while the question is open.
    desk.meanwhile = {
        desk.meanwhile = {}
        await desk.type("more ", in: window, wait: false)
        _ = await desk.until { desk.documents.status(file) == .changed }
        await desk.documents.settle()
    }
    desk.answers = [.save]
    close()
    let isSaved = await isGone()
    context.check("Save writes all of it and closes the tab", isSaved && desk.onDisk(path) == "mine more " + before, desk.onDisk(path))

    // And more once it is saved, before the tab is gone.
    await desk.open(path, in: window)
    await desk.type("then ", in: window)
    _ = desk.takeQuestions()
    let told = desk.documents.onChange
    desk.documents.onChange = { changed in
        told(changed)
        guard desk.documents.status(file) == .clean else { return }
        desk.documents.onChange = told
        desk.insert("late ", in: window)
    }
    desk.answers = [.save, .save]
    close()
    let isLateSaved = await isGone()
    context.check("text typed after saving is asked about, too", isLateSaved && desk.takeQuestions().count == 2
                  && desk.onDisk(path) == "then late mine more " + before, desk.onDisk(path))

    let saved = desk.onDisk(path)
    await desk.open(path, in: window)
    await desk.type("not this ", in: window)
    desk.answers = [.discard]
    close()
    let isGivenUp = await isGone()
    context.check("Don’t Save closes the tab and leaves the file", isGivenUp && desk.onDisk(path) == saved)
    await desk.open(path, in: window)
    let again = await desk.text(path, in: window)
    context.check("the text given up is gone", again == saved, again)
    _ = desk.takeQuestions()

    for (other, word) in [("docs/notes.txt", "a "), ("docs/guides/setup.md", "b ")] {
        await desk.open(other, in: window)
        await desk.type(word, in: window)
    }
    window.bar.onAction(.closeOthers(desk.tab(path, in: window)))
    let isAsked = await desk.until { !desk.questions.isEmpty }
    context.check("several files are asked about once", isAsked && desk.questions.map(Set.init) == [["setup.md", "notes.txt"]],
                  "\(desk.takeQuestions())")
    _ = await desk.calm(window)
    desk.answers = [.save]
    window.bar.onAction(.closeOthers(desk.tab(path, in: window)))
    let areClosed = await desk.until { desk.tabs(window) == ["README.md*"] }
    context.check("and saved together", areClosed && desk.onDisk("docs/notes.txt").hasPrefix("a ")
                  && desk.onDisk("docs/guides/setup.md").hasPrefix("b "))
    _ = desk.takeQuestions()

    window.bar.onAction(.selectFile(file))
    _ = await desk.until { window.fileInPage == file }
    await desk.type("last ", in: window)
    window.window?.performClose(nil)
    context.check("closing the window asks", await desk.until { desk.questions == [["README.md"]] })
    _ = await desk.calm(window)
    context.check("Cancel leaves the window", desk.app.windows.count == 1 && desk.documents.unsaved().count == 1)
    desk.answers = [.save]
    let isEnded = await desk.app.closeWindow(window.id)
    context.check("Save closes it", isEnded && desk.app.windows.isEmpty && desk.app.session.windows.isEmpty
                  && window.window?.isVisible == false && desk.onDisk(path) == "last " + saved, desk.onDisk(path))
}

/// Text the owner gave up is gone only when everything else is answered, too.
@MainActor private func checkGivingUp(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let first = desk.window(), second = desk.window(desk.work), readme = desk.file("docs/README.md")
    func isAlive(_ path: String, _ word: String, in window: WindowController) async -> Bool {
        let isShown = await desk.until { window.fileInPage == desk.file(path) && window.canType }
        let text = await desk.text(path, in: window)
        return isShown && text.hasPrefix(word) && desk.documents.unsaved(in: [desk.file(path)]).count == 1
    }
    await desk.open("docs/README.md", in: first)
    await desk.type("one ", in: first)
    await desk.open("work/plan.md", in: second)
    desk.meanwhile = {
        guard desk.questions.count == 1 else { return }
        await desk.type("two ", in: second)
    }
    desk.answers = [.discard, .cancel]
    let mayQuit = await desk.app.mayQuit()
    context.check("text from meanwhile is asked about on its own", !mayQuit && desk.questions == [["README.md"], ["plan.md"]], "\(desk.questions)")
    let isKept = await isAlive("docs/README.md", "one ", in: first)
    context.check("Cancel at the second question keeps what was given up at the first", isKept)
    _ = desk.takeQuestions()

    // Typed into the very file that was given up.
    desk.meanwhile = {
        switch desk.questions.count {
        case 1: await desk.type("more ", in: second)
        case 2:
            await desk.type("new ", in: first)
            await desk.documents.settle()
        default: break
        }
    }
    second.saveDocument(nil)
    _ = await desk.until { desk.documents.unsaved() == [readme] }
    desk.answers = [.discard, .discard, .cancel]
    let mayQuitNow = await desk.app.mayQuit()
    context.check("new text in a file given up is asked about again", !mayQuitNow && desk.questions == [["README.md"], ["plan.md"], ["README.md"]],
                  "\(desk.questions)")
    let isKeptAgain = await isAlive("docs/README.md", "one new ", in: first), isOtherKept = await isAlive("work/plan.md", "two more ", in: second)
    context.check("and Cancel keeps both", isKeptAgain && isOtherKept)
    _ = desk.takeQuestions()

    // An unsaved tab moves into the window while the owner is asked about closing it.
    desk.meanwhile = {
        guard desk.questions.count == 1 else { return }
        first.bar.onAction(.receive(.item(window: second.id, desk.tab("work/plan.md", in: second)), at: .between(before: nil)))
        _ = await desk.until { desk.app.inTransit.isEmpty }
    }
    desk.answers = [.discard, .cancel]
    let isClosed = await desk.app.closeWindow(first.id)
    context.check("a tab that moved in is asked about, too", !isClosed && desk.questions == [["README.md"], ["plan.md"]], "\(desk.questions)")
    let isPlanKept = await isAlive("work/plan.md", "two more ", in: first)
    first.bar.onAction(.selectFile(readme))
    let isReadmeKept = await isAlive("docs/README.md", "one new ", in: first)
    context.check("Cancel keeps the window with both texts", isPlanKept && isReadmeKept && desk.tabs(first).count == 2)
    desk.meanwhile = {}

    _ = try? await desk.documents.close(readme, unsaved: .discard)
    desk.app.change { _ in }
    _ = await desk.until { first.canType }
    let back = await desk.text("docs/README.md", in: first)
    context.check("a tab whose document was closed opens it again", back == desk.onDisk("docs/README.md"), back)
}

/// Orders of events that must not make the app wait for good, or ask twice.
@MainActor private func checkOverlaps(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let first = desk.window(), second = desk.window(desk.work)
    await desk.open("docs/README.md", in: first)
    await desk.type("one ", in: first)
    await desk.open("work/plan.md", in: second)
    await desk.type("two ", in: second)
    for _ in 0..<3 { first.closeTab(nil) }
    _ = await desk.until { !desk.questions.isEmpty }
    _ = await desk.calm(first)
    context.check("⌘W pressed again and again asks once after Cancel", desk.takeQuestions() == [["README.md"]] && desk.tabs(first) == ["README.md*"])

    if let real = first.window {
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        real.beginSheet(sheet, completionHandler: nil)
        first.closeTab(nil)
        let isAsked = await desk.until(0.3) { !desk.questions.isEmpty }
        real.endSheet(sheet)
        context.check("⌘W does nothing while a question is open", !isAsked)
        _ = await desk.calm(first)
        _ = desk.takeQuestions()
    }

    // Quitting while a window is being closed.
    var mayQuit: Bool?
    desk.meanwhile = {
        desk.meanwhile = {}
        Task { mayQuit = await desk.app.mayQuit() }
        try? await Task.sleep(for: .milliseconds(150))
    }
    desk.answers = [.save, .save]
    let isClosed = await desk.app.closeWindow(first.id)
    let isAnswered = await desk.until { mayQuit != nil }
    context.check("quitting waits for a window that is being closed", isClosed && desk.mostQuestionsAtOnce == 1, "\(desk.mostQuestionsAtOnce)")
    context.check("and then always comes to an answer", isAnswered && mayQuit == true && desk.questions == [["README.md"], ["plan.md"]]
                  && desk.onDisk("docs/README.md").hasPrefix("one ") && desk.onDisk("work/plan.md").hasPrefix("two "), "\(desk.questions)")

    // A tab moves while its file is still being read.
    let other = desk.window(), big = desk.file("docs/big.txt")
    await desk.open("docs/README.md", in: other)
    try desk.write(String(repeating: "some words in a line\n", count: 400_000), to: "docs/big.txt")
    other.sidebar(other.sidebar, open: big, isText: true, permanent: true)
    // The page is emptied right before the reading begins.
    _ = await desk.until { other.fileInPage == nil }
    second.bar.onAction(.receive(.item(window: other.id, desk.tab("docs/big.txt", in: other)), at: .between(before: nil)))
    var said: Set<String> = []
    let isShown = await desk.until(10) {
        if !second.page.message.isHidden { said.insert(second.page.message.text) }
        return second.fileInPage == big
    }
    context.check("a file that moves while it is read shows as soon as it is there", isShown && said.isSubset(of: ["Loading…"]), "\(said)")
}

/// The app closes its files to quit, and the owner still types in one that was clean.
@MainActor private func checkLateTyping(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let first = desk.window(), second = desk.window(desk.work), readme = desk.file("docs/README.md"), plan = desk.file("work/plan.md")
    await desk.open("docs/README.md", in: first)
    await desk.type("one ", in: first)
    await desk.open("work/plan.md", in: second)
    var lost: [String] = [], cancelled = 0
    // From the answer, and from when the closing starts.
    let moments = [0, 1, 2, 3, 4, 6].map { ($0, false) } + [0, 1, 3].map { ($0, true) }
    for (delay, isClosing) in moments {
        desk.meanwhile = {
            guard desk.questions.count == 1 else { return }
            Task {
                if isClosing { _ = await desk.until { !desk.app.inTransit.isEmpty } }
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                desk.insert("x", in: second)
            }
        }
        desk.answers = [.discard, .cancel]
        let mayQuit = await desk.app.mayQuit()
        _ = await desk.until { first.canType && second.canType }
        let text = await desk.text("docs/README.md", in: first)
        if !mayQuit {
            cancelled += 1
            if !text.hasPrefix("one ") { lost.append("\(delay) ms: \(desk.questions)") }
        }
        // As it was, for the next time.
        desk.answers = []
        _ = desk.takeQuestions()
        second.saveDocument(nil)
        _ = await desk.until { desk.documents.unsaved(in: [plan]).isEmpty }
        if desk.documents.unsaved(in: [readme]).isEmpty { await desk.type("one ", in: first) }
    }
    desk.meanwhile = {}
    context.check("text given up is still there after a late Cancel", lost.isEmpty, "\(lost), \(cancelled) times cancelled")

    // These tests don't end the app, so what was closed opens again, as after a Cancel.
    await desk.type("xyz", in: second)
    second.saveDocument(nil)
    _ = await desk.until { desk.documents.unsaved(in: [plan]).isEmpty }
    second.setMode(.preview)
    let before = try await second.bridge.view(plan)
    desk.answers = [.discard]
    let isClosed = await desk.app.mayQuit()
    _ = await desk.until { second.fileInPage == plan }
    let after = try await second.bridge.view(plan)
    context.check("a clean file is back at its place and in its mode", isClosed && before.anchor > 0 && after.anchor == before.anchor
                  && after.mode == .preview && second.page.header.mode == .preview, "\(before) \(after)")
    second.setMode(.contents)
    _ = desk.takeQuestions()
    await desk.type("one ", in: first)
    await desk.type("x", in: second)

    // What the owner clicks while the question is open.
    desk.meanwhile = {
        second.closeTab(nil)
        try? await Task.sleep(for: .milliseconds(30))
    }
    let mayQuit = await desk.app.mayQuit()
    _ = await desk.calm(second)
    try await Task.sleep(for: .milliseconds(50))
    context.check("Cancel sends away what waited in every window", !mayQuit && desk.tabs(second) == ["plan.md*"], "\(desk.tabs(second))")
}

/// A page stops answering right after the owner gave up the text of README.md: its own page, or that of a clean file.
@MainActor private func checkHangingPage(_ context: SelfTestContext, _ desk: TestDesk, isClean: Bool) async {
    let first = desk.window(), second = desk.window(desk.work), third = desk.window(), name = isClean ? "a clean page" : "the page itself"
    let hanging = isClean ? second : first
    await desk.open("docs/README.md", in: first)
    await desk.type("one ", in: first)
    await desk.open("work/plan.md", in: second)
    await desk.open("docs/guides/setup.md", in: third)
    var isStopped = false
    desk.meanwhile = {
        guard desk.questions.count == 1 else { return }
        isStopped = desk.signalPage(of: hanging, SIGSTOP)
        Task {
            _ = await desk.until(20) { !desk.app.inTransit.isEmpty }
            try? await Task.sleep(for: .milliseconds(200))
            desk.insert("x", in: third)
        }
    }
    desk.answers = [.discard, .cancel]
    let mayQuit = await desk.app.mayQuit()
    let isContinued = desk.signalPage(of: hanging, SIGCONT)
    _ = await desk.until { first.canType }
    let text = await desk.text("docs/README.md", in: first)
    context.check("\(name) hangs: no text is lost", isStopped && isContinued && (mayQuit || text.hasPrefix("one ")),
                  "\(mayQuit) \(desk.questions) \(text)")
    context.check("\(name) hangs: the app can quit", mayQuit, "\(desk.questions)")
}

@MainActor private func checkTrouble(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), path = "docs/README.md", file = desk.file(path)
    await desk.open(path, in: window)
    await desk.open("docs/notes.txt", in: window)
    await desk.type("other ", in: window)
    window.bar.onAction(.selectFile(file))
    _ = await desk.until { window.fileInPage == file }
    await desk.type("mine ", in: window)
    try desk.write("theirs\n", to: path)
    desk.answers = [.save]
    let isClosed = await desk.app.closeWindow(window.id)
    let text = await desk.text(path, in: window)
    context.check("a file that can’t be saved keeps its window", !isClosed && window.activeFile == file && desk.tabs(window).count == 2)
    context.check("with its text, and the newer file untouched", text.hasPrefix("mine ") && desk.onDisk(path) == "theirs\n", text)
    context.check("the bar asks what to do", window.page.bar != nil && desk.documents.status(file) == .conflict)
    desk.answerBar("Reload", in: window)
    let isReloaded = await desk.until { desk.documents.status(file) == .clean && window.page.bar == nil }
    let newer = await desk.text(path, in: window)
    context.check("Reload shows the newer text and takes the bar away", isReloaded && newer == "theirs\n", newer)

    let locked = desk.file("docs/locked.md")
    try desk.write("x", to: "docs/locked.md")
    chmod(locked.path, 0)
    window.sidebar(window.sidebar, open: locked, isText: true, permanent: true)
    context.check("an unreadable file says so", await desk.until { window.page.bar != nil && !window.page.message.isHidden })
    chmod(locked.path, 0o644)
    desk.answerBar("Try Again", in: window)
    context.check("Try Again shows it", await desk.until { window.fileInPage == locked && window.page.bar == nil })

    try Data([0x63, 0x61, 0x66, 0xE9]).write(to: desk.base.appending(path: "docs/old.txt"))
    await desk.open("docs/old.txt", in: window)
    await desk.type("你", in: window)
    window.saveDocument(nil)
    context.check("text its encoding can’t hold offers UTF-8", await desk.until { window.page.bar != nil })
    desk.answerBar("Save As UTF-8", in: window)
    let isSaved = await desk.until { desk.onDisk("docs/old.txt") == "你café" && window.page.bar == nil }
    context.check("and is saved so", isSaved, desk.onDisk("docs/old.txt"))
}

// MARK: - Folders and windows

@MainActor private func checkFolders(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), tree = window.sidebar.tree, setup = "docs/guides/setup.md"
    func drag(sidebarTo width: CGFloat) {
        window.container.sidebarWidth = width
        window.container.onSidebarChange?(width, window.container.hiddenByUser)
    }
    await desk.open("docs/README.md", in: window)
    await desk.open(setup, in: window)
    window.bar.onAction(.pile(item: desk.tab(setup, in: window), onto: desk.tab("docs/README.md", in: window)))
    await desk.type("unsaved ", in: window)
    window.sidebar(window.sidebar, didSetExpanded: desk.file("docs/guides"), true)
    drag(sidebarTo: 310)
    let tabs = desk.tabs(window)

    window.sidebar(window.sidebar, choose: desk.work, inNewWindow: false)
    let isListed = await desk.until { tree.outline.numberOfRows == 1 }
    context.check("another folder shows its own files and no tabs",
                  isListed && desk.tabs(window).isEmpty && window.sidebar.folders.current == desk.work)
    context.check("the page is empty then", await desk.until { window.fileInPage == nil && window.page.header.isHidden })
    context.check("the folder with unsaved text is marked", window.sidebar.folders.unsaved == [desk.docs])
    context.check("nothing was asked", desk.takeQuestions().isEmpty)
    await desk.open("work/plan.md", in: window)
    drag(sidebarTo: 200)

    window.showPreviousFolder(nil)
    context.check("flipping back restores tabs and piles", desk.tabs(window) == tabs && tabs == ["README.md+setup.md*"], "\(desk.tabs(window))")
    context.check("the page shows the active file again", await desk.until { window.fileInPage == desk.file(setup) })
    let text = await desk.text(setup, in: window)
    context.check("with its unsaved text", text.hasPrefix("unsaved ") && desk.documents.unsaved().count == 1, text)
    context.check("the sidebar has its width again", window.container.sidebarWidth == 310, "\(window.container.sidebarWidth)")
    context.check("the tree has its folders open again", await desk.until { tree.outline.numberOfRows == 6 })
    window.showPreviousFolder(nil)
    context.check("and once more goes to the other", desk.tabs(window) == ["plan.md*"] && window.container.sidebarWidth == 200)

    window.sidebar(window.sidebar, choose: desk.docs, inNewWindow: true)
    let second = desk.app.windows.values.first { $0 !== window }
    context.check("a ⌘-click opens a second window", desk.app.windows.count == 2 && second.map { desk.tabs($0) } == [])
    guard let second else { return }
    second.sidebar(second.sidebar, open: desk.file("docs/README.md"), isText: true, permanent: false)
    context.check("a file open elsewhere brings that window and folder forward", desk.front === window.window
                  && desk.app.state(window.id)?.current == desk.docs && desk.tabs(second).isEmpty
                  && window.activeFile == desk.file("docs/README.md"))

    window.sidebar(window.sidebar, setFavorite: desk.work, true)
    context.check("a star shows in every window", second.sidebar.folders.favorites == [desk.work])
    window.sidebar(window.sidebar, forget: desk.work)
    context.check("a forgotten folder leaves both lists",
                  second.sidebar.folders.favorites.isEmpty && second.sidebar.folders.recents == [desk.docs])
}

@MainActor private func checkMoving(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let first = desk.window(), second = desk.window(desk.work), path = "docs/README.md", before = desk.onDisk(path)
    let file = desk.file(path)
    await desk.open("docs/notes.txt", in: first)
    await desk.open(path, in: first)
    first.toggleMode(nil)
    let mode = first.page.header.mode
    // Preview takes no typing.
    for _ in 0..<500 {
        if try await first.bridge.view(file).mode == mode { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    // Not waited for: the text is on its way when the tab is let go of over the other window.
    await desk.type("moved ", in: first, wait: false)
    second.bar.onAction(.receive(.item(window: first.id, desk.tab(path, in: first)), at: .between(before: nil)))
    context.check("a tab moves to the other window", desk.tabs(second) == ["README.md*"] && desk.tabs(first) == ["notes.txt*"])
    context.check("the page there shows it", await desk.until { second.fileInPage == file })
    let text = await desk.text(path, in: second), left = await desk.text(path, in: first)
    context.check("with its unsaved text, down to the last key", text == "moved " + before && left == "not open", "\(text) | \(left)")
    context.check("its mark and its view", desk.documents.unsaved() == [file] && second.window?.isDocumentEdited == true
                  && first.window?.isDocumentEdited == false && second.page.header.mode == mode)
    context.check("nothing was asked or written", desk.takeQuestions().isEmpty && desk.onDisk(path) == before)
    second.saveDocument(nil)
    context.check("it saves from there", await desk.until { desk.onDisk(path) == "moved " + before }, desk.onDisk(path))

    await desk.open("work/plan.md", in: second)
    second.bar.onAction(.pile(item: desk.tab(path, in: second), onto: desk.tab("work/plan.md", in: second)))
    let pile = desk.tab(path, in: second)
    second.bar.onAction(.namePile(pile, "Both"))
    _ = await desk.until { second.fileInPage == second.activeFile }
    await desk.type("piled ", in: second)
    second.bar.onAction(.dropOnDesktop(.item(window: second.id, pile), at: NSPoint(x: 700, y: 600)))
    let third = desk.app.windows.values.first { $0 !== first && $0 !== second }
    guard let third else { return context.check("a pile dropped on the desktop gets a window", false) }
    context.check("a pile dropped on the desktop gets a window on the same folder",
                  desk.app.state(third.id)?.current == desk.work && desk.tabs(second).isEmpty)
    context.check("whole and with its name", desk.tabs(third) == ["plan.md+README.md*"]
                  && third.bar.strip.items.first?.pileName == "Both", "\(desk.tabs(third))")
    _ = await desk.until { third.fileInPage == third.activeFile }
    var piled = ""
    for path in [path, "work/plan.md"] { piled += await desk.text(path, in: third) }
    context.check("and its unsaved text", piled.contains("piled ") && desk.documents.unsaved().count == 1, piled)

    third.bar.onAction(.receive(.item(window: UUID(), UUID()), at: .between(before: nil)))
    context.check("a drag from a window that is gone does nothing", desk.tabs(third) == ["plan.md+README.md*"])
    let ports = TabPayload.file(window: nil, desk.file("docs/guides/ports.md"))
    first.bar.onAction(.receive(ports, at: .onto(desk.tab("docs/notes.txt", in: first))))
    context.check("a file from the tree piles onto a tab", desk.tabs(first) == ["notes.txt+ports.md*"], "\(desk.tabs(first))")
    let tree = first.sidebar.tree
    _ = await desk.until { tree.outline.numberOfRows > 2 }
    let given = (0..<tree.outline.numberOfRows).map { row -> TabPayload? in
        let item = tree.outline.item(atRow: row).flatMap { tree.outlineView(tree.outline, pasteboardWriterForItem: $0) }
        return TabPayload((item as? NSPasteboardItem)?.data(forType: TabPayload.type))
    }
    context.check("the tree gives away files, not folders", given.first == .some(nil) && given.contains(.file(window: nil, file)))
}

@MainActor private func checkQuitting(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let first = desk.window(), second = desk.window(desk.work), before = desk.onDisk("docs/README.md")
    let isFree = await desk.app.mayQuit()
    context.check("quitting asks nothing when nothing is unsaved", isFree && desk.takeQuestions().isEmpty)
    await desk.open("docs/README.md", in: first)
    await desk.type("one ", in: first)
    desk.app.openFolder(FileID(desk.docs.url.appending(path: "guides")), in: first.id)
    await desk.open("work/plan.md", in: second)
    await desk.type("two ", in: second, wait: false)
    let mayQuit = await desk.app.mayQuit()
    let asked = desk.takeQuestions()
    context.check("quitting lists the files of all windows and folders", asked.map(Set.init) == [["README.md", "plan.md"]], "\(asked)")
    context.check("Cancel keeps everything", !mayQuit && desk.documents.unsaved().count == 2 && desk.tabs(second) == ["plan.md*"]
                  && desk.onDisk("docs/README.md") == before)

    desk.answers = [.save]
    let answer = await desk.quitAsAppKit()
    context.check("Save All writes them", answer == true && desk.onDisk("docs/README.md") == "one " + before
                  && desk.onDisk("work/plan.md").hasPrefix("two "), "\(String(describing: answer))")
    await desk.type("three ", in: second)
    desk.answers = [.discard]
    let isGiven = await desk.app.mayQuit()
    context.check("Don’t Save leaves the files", isGiven && desk.onDisk("work/plan.md").hasPrefix("two "))
}

// MARK: - Layout

@MainActor private func checkLayout(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700)), container = window.container
    container.reducesMotion = { true }
    guard let real = window.window, let content = real.contentView, let frame = content.superview else { return }
    func resize(_ width: CGFloat) { real.setFrame(NSRect(x: 60, y: 60, width: width, height: 700), display: true) }
    await desk.open("docs/README.md", in: window)
    context.check("a wide window docks the sidebar", container.mode.sidebar == .docked(240))
    let isCounted = await desk.until { window.page.header.wordCount != nil }
    context.check("words are counted", isCounted && window.page.header.wordCount == 7, "\(window.page.header.wordCount ?? -1)")
    let zoom = real.standardWindowButton(.zoomButton).map { content.convert($0.bounds, from: $0).maxX } ?? .infinity
    context.check("the tabs start beside the window’s buttons", window.bar.frame.minY == 0 && zoom < window.bar.leadingInset, "\(zoom)")
    let tab = window.bar.frame(ofItem: desk.tab("docs/README.md", in: window)) ?? .zero
    func hit(_ y: CGFloat) -> NSView? { frame.hitTest(frame.convert(window.bar.convert(NSPoint(x: tab.midX, y: y), to: nil), from: nil)) }
    let close = real.standardWindowButton(.closeButton).map { content.convert($0.bounds, from: $0).midY } ?? 0
    context.check("and are as high as the tabs", abs(close - window.bar.frame.midY) <= 4, "\(close)")
    context.check("a press in the title bar reaches the tab", hit(tab.midY) is TabView && hit(tab.minY + TabView.top + 2) is TabView,
                  "\(String(describing: hit(tab.midY))) \(tab)")

    resize(600)
    context.check("a narrow window hides the sidebar", container.mode.sidebar == .hidden)
    let margin = try await window.web.callAsyncJavaScript(
        "return getComputedStyle(document.documentElement).getPropertyValue('--margin')", contentWorld: .page)
    context.check("the page has the window’s margin", margin as? String == "\(Int(container.mode.margin))px", "\(margin ?? "none")")
    window.toggleSidebar(nil)
    context.check("the command slides it over", container.mode.sidebar == .overlay)
    let press = NSEvent.mouseEvent(
        with: .leftMouseDown, location: window.bar.convert(NSPoint(x: tab.midX, y: tab.midY), to: nil), modifierFlags: [], timestamp: 0,
        windowNumber: real.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    (real as? AppWindow)?.onMouseDown(press)
    context.check("a press on the tabs closes it", container.mode.sidebar == .hidden)
    window.switchFolder(nil)
    let isShown = container.showsFolderMenu
    (real as? AppWindow)?.onMouseDown(press)
    context.check("and the folder menu", isShown && !container.showsFolderMenu)
    if container.mode.sidebar == .overlay { window.toggleSidebar(nil) }
    window.toggleSidebar(nil)
    window.toggleSidebar(nil)
    context.check("the page gets the keyboard back", real.firstResponder === window.web, "\(String(describing: real.firstResponder))")

    resize(500)
    window.page.header.layoutSubtreeIfNeeded()
    context.check("under 520 the word count hides", window.page.header.words.isHidden && !window.page.header.preview.isHidden)
    resize(1200)
    context.check("wide again it docks", container.mode.sidebar == .docked(240))
    context.check("the window can’t get too small", real.minSize == LayoutMode.smallestWindow, "\(real.minSize) \(real.contentMinSize)")
    window.toggleSidebar(nil)
    context.check("a hidden sidebar and the frame are remembered",
                  desk.app.state(window.id)?.sidebarHidden == true && desk.app.state(window.id)?.frame == real.frame)
}

/// Who has the keyboard after a file is picked.
@MainActor private func checkKeyboard(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), tree = window.sidebar.tree.outline
    guard let real = window.window else { return }
    func check(_ name: String, _ path: String, permanent: Bool = true) async {
        real.makeFirstResponder(tree)
        await desk.open(path, in: window, permanent: permanent)
        context.check(name, await desk.until(1) { real.firstResponder === window.web }, "\(String(describing: real.firstResponder))")
    }
    await check("a file opened by double-click gets the keyboard", "docs/README.md")
    await check("so does the second one", "docs/notes.txt")
    await check("and one opened by a click", "docs/guides/setup.md", permanent: false)
    await check("a file that is open already", "docs/README.md")
    await check("and the one in front", "docs/README.md")

    real.makeFirstResponder(tree)
    window.sidebar(window.sidebar, open: desk.file("docs/paper.pdf"), isText: false, permanent: true)
    window.showNextTab(nil)
    _ = await desk.until { window.canType }
    context.check("what isn’t text, and another tab, leave it in the tree", real.firstResponder === tree)

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
    real.contentView?.addSubview(field)
    real.makeFirstResponder(field)
    await desk.open("docs/notes.txt", in: window)
    _ = await desk.until { window.canType }
    try await Task.sleep(for: .milliseconds(100))
    context.check("a text field keeps it", field.currentEditor() != nil && real.firstResponder === field.currentEditor())
    field.removeFromSuperview()
    window.switchFolder(nil)
    let inMenu = real.firstResponder
    await desk.open("docs/README.md", in: window)
    _ = await desk.until { window.canType }
    try await Task.sleep(for: .milliseconds(100))
    context.check("and so does the folder menu", window.container.showsFolderMenu && real.firstResponder === inMenu)
}

// MARK: - Commands

@MainActor private func checkCommands(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), recents = RecentFolders { desk.app.session.recents }
    let saved = SavedFolders({ desk.app.session.favorites }, names: { desk.app.session.folderNames })
    let bar = Menus.main(recents: recents, saved: saved), items = bar.items.flatMap { $0.submenu!.items }
    let readme = desk.file("docs/README.md"), notes = desk.file("docs/notes.txt")
    func item(_ title: String) -> NSMenuItem { items.first { $0.title == title } ?? NSMenuItem() }
    func isOn(_ title: String) -> Bool { window.validateMenuItem(item(title)) }
    let keys = items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
    context.check("no shortcut is given twice", Set(keys).count == keys.count, "\(keys)")
    let takers: [NSObject] = [window, window.web, window.window!, NSApp]
    let homeless = items.filter { item in !item.hasSubmenu && item.action.map { action in !takers.contains { $0.responds(to: action) } } ?? false }
    context.check("every item has someone to do it", homeless.isEmpty, "\(homeless.map(\.title))")
    let early = ["Save", "Contents", "Read Only", "Previous Folder", "Next Tab", "Files in This Pile"].filter(isOn)
    context.check("without a file there is nothing to save or switch", early.isEmpty && !window.canType, "\(early)")

    await desk.open("docs/README.md", in: window)
    context.check("Markdown opens as the settings say", window.page.header.mode == desk.app.session.preferences.markdownOpensIn)
    window.page.header.preview.performClick(nil)
    window.page.header.contents.performClick(nil)
    context.check("the switch changes the view", window.page.header.mode == .contents && isOn("Contents")
                  && item("Contents").state == .on && isOn("Preview") && item("Preview").state == .off)
    window.toggleMode(nil)
    var inPage = ViewMode.contents
    for _ in 0..<100 where inPage != .preview {
        inPage = try await window.bridge.view(readme).mode
        try await Task.sleep(for: .milliseconds(10))
    }
    context.check("also in the page", inPage == .preview && window.page.header.mode == .preview)
    window.toggleMode(nil)

    let before = await desk.text("docs/README.md", in: window)
    await desk.type("typed", in: window)
    context.check("Save is on after typing", isOn("Save") && window.canType)
    window.web.undo(nil)
    let isUndone = await desk.until { desk.documents.unsaved().isEmpty }
    let undone = await desk.text("docs/README.md", in: window)
    context.check("Undo reaches the page", isUndone && !isOn("Save") && undone == before, undone)
    window.web.redo(nil)
    context.check("Redo too", await desk.until { desk.documents.unsaved().count == 1 })
    window.web.undo(nil)
    _ = await desk.until { desk.documents.unsaved().isEmpty }

    window.toggleReadOnly(nil)
    let isLocked = await desk.until { !window.canType }
    context.check("Read Only locks the file", isLocked && isOn("Read Only") && item("Read Only").state == .on
                  && !window.page.header.lock.isHidden)
    window.toggleReadOnly(nil)
    context.check("and lets go again", await desk.until { window.canType })
    window.toggleReadOnly(nil)
    // The page reports a new reading place before the file is locked.
    var place = desk.app.session.windows[0].workspaces[desk.docs]?.views[readme] ?? ViewState()
    place.topLine = 3
    desk.app.note(place, of: readme)
    _ = await desk.until { !window.page.header.lock.isHidden }
    let kept = desk.app.session.windows[0].workspaces[desk.docs]?.views[readme]
    context.check("a reading place reported in the same moment stays", kept?.topLine == 3 && kept?.readOnly == true, "\(String(describing: kept))")
    window.toggleReadOnly(nil)
    _ = await desk.until { window.canType }

    let start = StartWindowController(app: desk.app)
    context.check("⌘W closes the start page, too", start.responds(to: #selector(WindowController.closeTab)))
    context.check("the app menu has the services", bar.items.first?.submenu?.items.contains { $0.title == "Services" && $0.hasSubmenu } == true)

    await desk.open("docs/notes.txt", in: window)
    window.showNextTab(nil)
    let next = window.activeFile
    window.showPreviousTab(nil)
    context.check("the tab commands go round", next == readme && window.activeFile == notes)
    window.closeTab(nil)
    context.check("Close Tab closes one", await desk.until { desk.tabs(window) == ["README.md*"] })
    try desk.write("%PDF", to: "docs/paper.pdf")
    try desk.write("x", to: "docs/disk.dmg")
    window.toggleAllFiles(nil)
    window.sidebar.tree.refresh()
    context.check("Show All Files lists the others", await desk.until { window.sidebar.tree.outline.numberOfRows == 5 }
                  && isOn("Show All Files") && item("Show All Files").state == .on)

    func pick(_ path: String) async -> [String] {
        window.sidebar(window.sidebar, open: desk.file(path), isText: false, permanent: true)
        _ = await desk.until { !desk.sent.isEmpty }
        return desk.takeSent()
    }
    let image = await pick("docs/disk.dmg")
    context.check("a disk image is only shown", image == ["finder disk.dmg"], "\(image)")
    chmod(desk.file("docs/paper.pdf").path, 0o755)
    let program = await pick("docs/paper.pdf")
    context.check("so is what can be run", program == ["finder paper.pdf"], "\(program)")
    window.bar.onAction(.copyPath(notes))
    window.bar.onAction(.showInFinder(notes))
    context.check("path and Finder", desk.takeSent() == ["copy \(notes.path)", "finder notes.txt"])

    let menu = NSMenu()
    recents.menuNeedsUpdate(menu)
    context.check("Open Recent lists the folders", menu.items.map(\.title) == ["docs"])
}

@MainActor private func checkDropping(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let content = window.content
    func drop(_ url: String, on view: NSView) -> Bool {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(url, forType: .fileURL)
        pasteboard.writeObjects([item])
        let drag = TestDrag(pasteboard)
        return view.draggingEntered(drag) != [] && view.prepareForDragOperation(drag) && view.performDragOperation(drag)
    }
    context.check("an address of the web is not taken", !drop("https://example.invalid/x", on: content))
    await desk.open("docs/README.md", in: window)
    let isTaken = drop(desk.file("docs/notes.txt").url.absoluteString, on: window.web)
    context.check("a text file dropped on the page opens in a tab",
                  await desk.until { window.fileInPage == desk.file("docs/notes.txt") } && isTaken)
    context.check("and puts nothing into the text", desk.documents.unsaved().isEmpty)
    let onPage = drop(desk.work.url.absoluteString, on: window.web)
    context.check("a folder dropped on the page is switched to",
                  await desk.until { desk.app.state(window.id)?.current == desk.work } && onPage)
    let onTabs = drop(desk.docs.url.absoluteString, on: content)
    context.check("and one dropped elsewhere", await desk.until { desk.app.state(window.id)?.current == desk.docs } && onTabs)
}

@MainActor private func checkCrash(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(), readme = desk.file("docs/README.md"), notes = desk.file("docs/notes.txt")
    await desk.open("docs/notes.txt", in: window)
    await desk.open("docs/README.md", in: window)
    await desk.type("kept ", in: window)
    let before = await desk.text("docs/README.md", in: window)
    guard desk.signalPage(of: window, SIGKILL) else { return context.check("found the page's process", false) }
    context.check("the page ends", await desk.until { window.fileInPage == nil })
    context.check("and comes back with the active file", await desk.until { window.fileInPage == readme })
    let after = await desk.text("docs/README.md", in: window)
    context.check("with its unsaved text", after == before && after.hasPrefix("kept ") && desk.documents.unsaved().count == 1, after)
    window.bar.onAction(.selectFile(notes))
    context.check("the other tabs work too", await desk.until { window.fileInPage == notes })
}

// MARK: - Pictures

@MainActor private func savePictures(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let folder = context.supportDirectory.appending(path: "pictures")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try desk.write("""
        # Local environment

        This folder runs everything on your machine. Databases, messaging and the background workers all start in containers.

        ## Before you start

        - Docker needs at least 8 GB of memory.
        - Ports 1433, 27017 and 9092 must be free.

        ```bash
        cd local-env
        docker compose up -d
        ```

        The first start takes about two minutes.
        """, to: "docs/README.md")
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1100, height: 700))
    guard let real = window.window else { return }
    window.container.reducesMotion = { true }
    window.sidebar(window.sidebar, didSetExpanded: desk.file("docs/guides"), true)
    window.sidebar.tree.show(desk.docs, options: desk.app.session.preferences.listing, expanded: ["guides"])
    for path in ["docs/notes.txt", "docs/guides/setup.md", "docs/guides/docker.md", "docs/guides/ports.md", "docs/README.md"] {
        await desk.open(path, in: window)
    }
    for path in ["docs/guides/docker.md", "docs/guides/ports.md"] {
        window.bar.onAction(.pile(item: desk.tab(path, in: window), onto: desk.tab("docs/guides/setup.md", in: window)))
    }
    window.bar.onAction(.namePile(desk.tab("docs/guides/setup.md", in: window), "Guides"))
    window.bar.onAction(.selectFile(desk.file("docs/README.md")))
    _ = await desk.until { window.canType && window.sidebar.tree.outline.numberOfRows == 6 }
    // Something unsaved, for the mark.
    await desk.type("\n", in: window)

    func save(_ name: String, prepare: () -> Void = {}) async throws {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            real.appearance = NSAppearance(named: appearance)
            prepare()
            _ = await desk.until { window.page.header.wordCount != nil }
            // For the page to take on the new size and colors.
            try await Task.sleep(for: .milliseconds(150))
            let picture = try await desk.picture(window)
            try picture.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "window-\(name)-\(look).png"))
        }
    }
    for width in [1100, 640, 420] as [CGFloat] {
        real.setFrame(NSRect(x: 60, y: 60, width: width, height: width == 420 ? 420 : 700), display: true)
        try await save("\(Int(width))")
        if window.container.mode.sidebar == .hidden {
            window.toggleSidebar(nil)
            try await save("\(Int(width))-sidebar")
            window.toggleSidebar(nil)
        }
    }
    real.setFrame(NSRect(x: 60, y: 60, width: 1100, height: 700), display: true)
    window.bar.onAction(.selectFile(desk.file("docs/guides/setup.md")))
    _ = await desk.until { window.fileInPage == desk.file("docs/guides/setup.md") }
    try await save("1100-pile") {
        // A list takes on the window's look when it opens.
        window.bar.closeList()
        window.showPile(nil)
    }
    window.bar.closeList()

    let readme = desk.file("docs/README.md")
    window.bar.onAction(.selectFile(readme))
    try desk.write("Theirs.\n", to: "docs/README.md")
    await desk.documents.fileChangedOnDisk(readme)
    _ = await desk.until { window.canType && window.page.bar != nil }
    real.setFrame(NSRect(x: 60, y: 60, width: 640, height: 420), display: true)
    try await save("640-conflict")

    desk.app.change { $0.setFavorite(desk.work.url, true) }
    desk.app.openFolder(desk.work, in: window.id)
    let start = StartWindowController(app: desk.app)
    start.window?.setContentSize(NSSize(width: 640, height: 420))
    if let view = start.window?.contentView?.superview, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "window-640-start.png"))
    }
    let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("window-") }.count
    context.check("pictures are drawn", saved == 15, "\(saved)")
}
