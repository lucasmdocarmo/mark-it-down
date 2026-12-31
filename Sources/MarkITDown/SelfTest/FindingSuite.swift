import AppKit
import MarkITDownCore
import Synchronization

extension SelfTestSuite {
    /// Find and replace with the real page, and the panels for finding files, headings and recent files.
    static let finding = SelfTestSuite(name: "finding") { context in
        let test = TestFinding()
        defer { test.window.close() }
        try await checkFinding(context, test)
        try await checkReplacing(context, test)
        try await checkPreview(context, test)
        try await checkEndless(context, test)
        try await checkLargeReplace(context, test)
        try await checkOutline(context, test)
        try await checkOpenByName(context)
        try await checkSwitcher(context)
        try await savePictures(context)
        context.check("never took the keyboard", !NSApp.isActive && !test.window.isKeyWindow)
    }
}

/// The page with a find bar above it, connected as the app's window does it.
@MainActor private final class TestFinding {
    let editor = TestEditor(inWindow: false)
    let bar = FindBar()
    let window = QuietWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 480), styleMask: .borderless,
                             backing: .buffered, defer: false)
    let outline = OutlineView()
    private(set) var file: FileID!
    private(set) var statuses: [String] = []
    var failures: [any Error] = []
    private(set) var number = 0

    init() {
        window.isReleasedWhenClosed = false
        let content = FlippedView(frame: window.contentView!.bounds)
        window.contentView = content
        [editor.view, bar].forEach(content.addSubview)
        bar.canReplace = true
        bar.onResize = { [unowned self] in arrange() }
        bar.send = { [unowned self] request in
            if case .search(let search, _, _) = request { number = search }
            Task { do { try await editor.bridge.find(file, request) } catch { failures.append(error) } }
        }
        editor.bridge.onMessage = { [unowned self] message in
            if case .found(file, let report) = message {
                bar.show(report)
                statuses.append(bar.status.stringValue)
            }
            if case .view(file, let view) = message { outline.topLine = view.topLine }
        }
        arrange()
        // Behind the owner's windows, WebKit would draw nothing and report no scrolling.
        window.orderFrontRegardless()
        window.makeFirstResponder(editor.view)
    }

    private func arrange() {
        let size = window.frame.size, height = bar.fittingHeight
        bar.frame = NSRect(x: 0, y: 0, width: size.width, height: height)
        editor.view.frame = NSRect(x: 0, y: height, width: size.width, height: size.height - height)
    }

    func open(_ text: String, view: ViewState = ViewState()) async throws -> TextMirror {
        let (file, mirror) = try await editor.open(text, view: view)
        self.file = file
        statuses = []
        return mirror
    }

    /// Types into the bar as the owner would.
    func search(_ text: String, regexp: Bool = false) {
        bar.isRegexp.state = regexp ? .on : .off
        bar.field.stringValue = text
        statuses = []
        bar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: bar.field))
    }

    var status: String { bar.status.stringValue }
    func until(_ expected: String, _ seconds: Double = 5) async throws -> Bool {
        try await editor.until(seconds) { self.status == expected }
        return status == expected
    }

    /// As the bar would, had it not switched its buttons off.
    func replaceAll(with text: String) async throws {
        statuses = []
        try await editor.bridge.find(file, .replace(search: number, with: text, all: true))
    }

    func selection() async throws -> String { try await editor.bridge.selectedText(file) }

    /// Texts of the marks in the page, and whether the current one is in view.
    func marks() async throws -> String {
        try await editor.page("""
            const box = document.querySelector('.cm-scroller').getBoundingClientRect();
            const inView = (mark) => { const { top, bottom } = mark.getBoundingClientRect(); return top >= box.top && bottom <= box.bottom; };
            return [...document.querySelectorAll('.cm-found')].map((mark) =>
              mark.textContent + (mark.classList.contains('cm-found-current') ? inView(mark) ? '*' : '?' : '')).join(' ');
            """)
    }
}

@MainActor private func takesAsTyped(_ field: NSControl) -> Bool {
    guard let editor = field.currentEditor() as? NSTextView else { return false }
    return ![editor.isAutomaticSpellingCorrectionEnabled, editor.isAutomaticTextReplacementEnabled,
             editor.isAutomaticQuoteSubstitutionEnabled, editor.isAutomaticDashSubstitutionEnabled,
             editor.isContinuousSpellCheckingEnabled].contains(true)
}

@MainActor private func press(_ field: NSControl, _ selector: Selector, in delegate: any NSControlTextEditingDelegate) {
    _ = delegate.control?(field, textView: NSTextView(), doCommandBy: selector)
}

// MARK: - Find

@MainActor private func checkFinding(_ context: SelfTestContext, _ test: TestFinding) async throws {
    let filler = (0..<200).map { "line \($0)\n" }.joined()
    _ = try await test.open("Cat cat\n\(filler)concat\n")
    test.bar.start()
    context.check("⌘F puts the keyboard into the field", test.bar.field.currentEditor() != nil)
    context.check("which takes what is typed as it is", takesAsTyped(test.bar.field))
    test.window.makeFirstResponder(test.bar.replacement)
    context.check("as does the replacement", takesAsTyped(test.bar.replacement))
    test.window.makeFirstResponder(test.bar.field)
    test.search("cat")
    context.check("the first match and the count", try await test.until("1 of 3"), test.status)
    context.check("the matches in view are marked", try await test.marks() == "Cat* cat", try await test.marks())
    press(test.bar.field, #selector(NSResponder.insertNewline), in: test.bar)
    context.check("Return goes on", try await test.until("2 of 3"), test.status)
    test.bar.nextButton.performClick(nil)
    context.check("the next button, too", try await test.until("3 of 3"), test.status)
    try await Task.sleep(for: .milliseconds(100))
    context.check("the page scrolls to a match out of view", try await test.marks() == "cat*", try await test.marks())
    test.bar.findPrevious()
    context.check("⇧⌘G goes back", try await test.until("2 of 3"), test.status)
    test.bar.matchCase.performClick(nil)
    context.check("match case", try await test.until("1 of 2"), test.status)
    test.bar.wholeWord.performClick(nil)
    context.check("whole word", try await test.until("1 of 1"), test.status)
    test.bar.matchCase.performClick(nil)
    test.bar.wholeWord.performClick(nil)
    test.search("(", regexp: true)
    context.check("a wrong expression is named, not thrown", try await test.until("Not an expression") && test.failures.isEmpty)
    context.check("and can't be stepped through", !test.bar.nextButton.isEnabled)
    test.search("^", regexp: true)
    try await test.editor.until { test.status.hasSuffix(" of 203") }
    let thin = try await test.editor.page("""
        const mark = document.querySelector('.cm-found-current'), { width, height } = mark?.getBoundingClientRect() ?? {};
        return `${width > 0 && width <= 3 && height > 8} ${getComputedStyle(mark).backgroundColor !== 'rgba(0, 0, 0, 0)'}`;
        """)
    context.check("a match without text has a thin mark", thin == "true true", thin)
    test.search("nowhere")
    context.check("no match", try await test.until("No matches"), test.status)

    try await test.editor.bridge.command("selectAll")
    test.search("line 19", regexp: false)
    _ = try await test.until("1 of 11")
    test.bar.find(selection: try await test.selection())
    context.check("⌘E takes the selected text and stays there", try await test.until("1 of 11"), test.status)
    context.check("into the field", test.bar.field.stringValue == "line 19")
    var closed = false
    test.bar.onClose = { closed = true }
    press(test.bar.field, #selector(NSResponder.cancelOperation), in: test.bar)
    try await Task.sleep(for: .milliseconds(100))
    let marks = try await test.marks()
    context.check("Escape closes and takes the marks away", closed && marks == "", marks)
    test.bar.findNext()
    context.check("⌘G after that goes on from the selection", try await test.until("2 of 11"), test.status)
    test.bar.show(FindReport(search: 0, count: 7))
    context.check("a report about another search is ignored", test.status == "2 of 11")

    test.bar.show(FindReport(search: test.number, count: 10_000, more: true, current: 9_999))
    context.check("a long count has room", test.status == "9,999 of 10,000+"
        && test.bar.status.intrinsicContentSize.width <= test.bar.status.frame.width, test.status)

    let first = test.file!
    _ = try await test.open("line 19 here, too")
    test.bar.fileChanged()
    context.check("another file is searched without going anywhere", try await test.until("1"), test.status)
    context.check("not even the selection", try await test.selection() == "")
    do {
        try await test.editor.bridge.find(first, .step(search: 1, forward: true))
        context.check("a file that is not shown is refused", false)
    } catch { context.check("a file that is not shown is refused", true) }
}

@MainActor private func checkReplacing(_ context: SelfTestContext, _ test: TestFinding) async throws {
    let original = "cat\r\nCat 👋cat\ncat\r"
    let mirror = try await test.open(original)
    test.search("cat")
    _ = try await test.until("1 of 4")
    test.bar.replacement.stringValue = "a dog"
    press(test.bar.replacement, #selector(NSResponder.insertNewline), in: test.bar)
    context.check("replacing one goes to the next", try await test.until("1 of 3"), test.status)
    context.check("the app has it", try mirror.buffer.encoded() == Data("a dog\r\nCat 👋cat\ncat\r".utf8))
    let version = mirror.version
    test.bar.replaceAllButton.performClick(nil)
    context.check("replacing all says how many", try await test.until("3 replaced"), test.status)
    context.check("and keeps every line end", try mirror.buffer.encoded() == Data("a dog\r\na dog 👋a dog\na dog\r".utf8))
    context.check("as one edit", mirror.version == version + 1)
    try await test.editor.bridge.command("undo")
    _ = try await test.editor.bridge.flush(test.file)
    context.check("and one step to undo", try mirror.buffer.encoded() == Data("a dog\r\nCat 👋cat\ncat\r".utf8))

    // The new text and the press come before the bar has heard of either.
    let shown = try await test.open("cat one")
    test.bar.fileChanged()
    test.search("cat")
    _ = try await test.until("1 of 1")
    let disk = "cat from disk, cat one", seen = shown.version
    _ = try await test.editor.bridge.reload(test.file, with: try TextBuffer(data: Data(disk.utf8)), ifStill: seen)
    try await test.replaceAll(with: "dog")
    context.check("Replace All right after a reload only searches again", try await test.until("Text changed"), test.status)
    _ = try await test.editor.bridge.flush(test.file)
    context.check("and leaves the text", try shown.buffer.encoded() == Data(disk.utf8))

    // WebKit and Node don't tell characters apart in the same way.
    let whole = try await test.open("cafe\u{301} x² 2 cafe 👍🏽 👍")
    test.bar.fileChanged()
    for (text, replacement) in [("cafe", "tea"), ("2", "3"), ("👍", "ok")] {
        test.search(text)
        context.check("\(text) is there once", try await test.until("1 of 1"), test.status)
        try await test.replaceAll(with: replacement)
        _ = try await test.until("1 replaced")
    }
    context.check("no character is replaced in part",
                  try whole.buffer.encoded() == Data("cafe\u{301} x² 3 tea 👍🏽 ok".utf8))

    try await test.editor.bridge.setReadOnly(test.file, true)
    test.bar.canReplace = false
    context.check("replacing is not offered where it can't be done",
                  test.bar.replacement.isHidden && test.bar.replaceAllButton.isHidden && test.bar.fittingHeight == 36)
    let before = test.failures.count
    do {
        try await test.editor.bridge.find(test.file, .replace(search: 1, with: "x", all: true))
        context.check("nor done by the page", false)
    } catch { context.check("nor done by the page", test.failures.count == before) }
    test.bar.canReplace = true
}

/// There is no Preview here yet, so a block that hides its text stands in for a table.
@MainActor private func checkPreview(_ context: SelfTestContext, _ test: TestFinding) async throws {
    let filler = (0..<150).map { "line \($0)\n" }.joined()
    let mirror = try await test.open(filler + "| cell |\n| other |\nend\n" + filler, view: ViewState(mode: .preview))
    let from = filler.utf16.count, to = from + "| cell |\n| other |".utf16.count
    try await test.editor.page("""
        const content = document.querySelector('.cm-content');
        let tile = content.cmTile ?? content.cmView;
        while (tile.parent) tile = tile.parent;
        const view = tile.view, EditorView = view.constructor;
        const StateEffect = EditorView.scrollIntoView(0).constructor;
        // Any mark leads to the class that makes decorations.
        window.standIn = { view, EditorView, StateEffect };
        return 'ok';
        """)
    test.search("cell")
    context.check("text in a block is found", try await test.until("1 of 1"), test.status)
    let hidden = try await test.editor.page("""
        const { view, EditorView, StateEffect } = window.standIn;
        const mark = view.state.facet(EditorView.decorations).map((set) => typeof set === 'function' ? set(view) : set)
          .find((set) => set.size).iter().value;
        const Decoration = Object.getPrototypeOf(mark.constructor);
        const block = Decoration.set(Decoration.replace({ block: true }).range(from, to));
        view.scrollDOM.scrollTop = 0;
        view.dispatch({ effects: StateEffect.appendConfig.of(EditorView.decorations.of(block)), selection: { anchor: 0 } });
        return String(view.contentDOM.textContent.includes('cell'));
        """, ["from": from, "to": to])
    test.bar.findNext()
    context.check("and gone to", try await test.until("1 of 1") && hidden == "false", hidden)
    try await Task.sleep(for: .milliseconds(100))
    let inView = try await test.editor.page("""
        const { view } = window.standIn, box = view.scrollDOM.getBoundingClientRect(), place = view.coordsAtPos(from);
        return String(place !== null && place.top >= box.top && place.bottom <= box.bottom);
        """, ["from": from])
    context.check("although its text is not drawn", inView == "true", inView)
    do {
        try await test.editor.bridge.find(test.file, .replace(search: 1, with: "x", all: true))
        context.check("the page does not replace in Preview", false)
    } catch { context.check("the page does not replace in Preview", mirror.version == 0, "\(error)") }
}

@MainActor private func checkEndless(_ context: SelfTestContext, _ test: TestFinding) async throws {
    // WebKit gives up on a single line after a while, but there are many.
    _ = try await test.open(String(repeating: String(repeating: "a", count: 60) + "b\n", count: 200) + "word")
    let started = ContinuousClock.now
    test.search("(a+)+$", regexp: true)
    var slowest = Duration.zero
    while [nil, "Working…"].contains(test.statuses.last), ContinuousClock.now - started < .seconds(8) {
        let asked = ContinuousClock.now
        _ = try await test.selection()
        slowest = max(slowest, ContinuousClock.now - asked)
        try await Task.sleep(for: .milliseconds(20))
    }
    context.check("an endless expression comes to an end", test.status == "Too slow, stopped",
                  "\(test.status) after \(ContinuousClock.now - started)")
    context.check("and the page answers meanwhile", slowest < .seconds(1), "\(slowest)")
    // A single line, on which WebKit gives up by itself and says that nothing matches.
    let prose = "the quick brown fox jumps over the lazy dog and then runs home again to sleep under the old oak by the river."
    let text = "a;\n\(prose)\nb;\nword"
    let mirror = try await test.open(text)
    test.search("(\\w+\\s?)+;", regexp: true)
    context.check("half a result is none", try await test.until("Too slow, stopped"), test.status)
    try await test.replaceAll(with: "x")
    try await test.editor.until { test.statuses.last == "Too slow, stopped" }
    context.check("and replaces nothing", test.statuses.last == "Too slow, stopped" && mirror.version == 0,
                  "\(test.statuses) \(mirror.version)")
    // Here WebKit would say after a tenth of a second that nothing matches.
    _ = try await test.open(String(repeating: "abababa\n", count: 150_000) + "word")
    test.search("(a|b|\\s)+", regexp: true)
    context.check("nor is an expression tried on more than it can take", try await test.until("Too slow, stopped"), test.status)
    test.search("word")
    context.check("the next search works", try await test.until("1 of 1"), test.status)
}

@MainActor private func checkLargeReplace(_ context: SelfTestContext, _ test: TestFinding) async throws {
    let line = "The quick brown fox 🦊 jumps.\r\n", count = 170_000
    let mirror = try await test.open(String(repeating: line, count: count) + "one\n")
    test.search("fox")
    context.check("over 5 MB: counting stops", try await test.until("1 of 10,000+"), test.status)
    try await test.replaceAll(with: "wolf")
    try await test.editor.page("window.standIn.view.dispatch({ changes: { from: 0, insert: ' ' } }); return ''")
    context.check("typing meanwhile takes a Replace All back", try await test.until("Text changed", 15), test.status)
    context.check("and nothing is replaced", mirror.version == 1 && test.bar.replaceAllButton.isEnabled, "\(mirror.version)")
    test.bar.replacement.stringValue = "cat"
    let started = ContinuousClock.now
    test.bar.replaceAllButton.performClick(nil)
    var stall = Duration.zero, last = started
    try await test.editor.until(15) {
        stall = max(stall, ContinuousClock.now - last)
        last = ContinuousClock.now
        return test.status == "170,000 replaced"
    }
    context.check("all are replaced", test.status == "170,000 replaced",
                  "\(test.status) after \(ContinuousClock.now - started), the app itself held up for \(stall)")
    context.check("it says when it is busy", test.statuses.contains("Working…"))
    _ = try await test.editor.bridge.flush(test.file)
    let expected = " " + String(repeating: "The quick brown cat 🦊 jumps.\r\n", count: count) + "one\n"
    context.check("and the app's copy is right", try mirror.buffer.encoded() == Data(expected.utf8), "version \(mirror.version)")
}

// MARK: - Outline

@MainActor private func click(_ table: NSTableView, _ row: Int) {
    // `clickedRow` is only set by a real click, which would need the pointer.
    let rect = table.rect(ofRow: row), window = table.window!
    let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    // The table waits for the release in a loop of its own.
    NSApp.postEvent(event(.leftMouseUp), atStart: false)
    table.mouseDown(with: event(.leftMouseDown))
}

@MainActor private func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], _ type: NSEvent.EventType = .keyDown,
                            in window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
}

@MainActor private func checkOutline(_ context: SelfTestContext, _ test: TestFinding) async throws {
    let part = (0..<60).map { "line \($0)\n" }.joined()
    _ = try await test.open("# One\n\(part)## Two\n\(part)### Three\nend\n")
    let outline = test.outline
    outline.frame = NSRect(x: 0, y: 0, width: 240, height: 300)
    test.window.contentView!.addSubview(outline)
    defer { outline.removeFromSuperview() }
    context.check("without headings the section needs no room", outline.fittingHeight == 0 && outline.header.isHidden)

    outline.topLine = 0
    outline.headings = [Heading(level: 1, text: "One", line: 0), Heading(level: 2, text: "Two", line: 61),
                        Heading(level: 3, text: "Three\n<b>", line: 122)]
    var chosen: [Int] = []
    outline.onChoose = { line in
        chosen.append(line)
        Task { do { try await test.editor.bridge.reveal(test.file, line: line) } catch { test.failures.append(error) } }
    }
    test.window.layoutIfNeeded()
    let scroll = outline.table.enclosingScrollView!, whole = outline.fittingHeight
    context.check("with headings it has a header and room for all", !outline.header.isHidden && whole == 30 + 3 * 26 + 6)
    var collapsed: [Bool] = [], resized = 0
    outline.onCollapse = { collapsed.append($0) }
    outline.onResize = { resized += 1 }
    outline.header.performClick(nil)
    context.check("the header collapses it", collapsed == [true] && resized == 1 && scroll.isHidden && outline.fittingHeight == 30
        && !outline.header.isAccessibilityExpanded())
    outline.header.performClick(nil)
    context.check("and opens it again", collapsed == [true, false] && !scroll.isHidden && outline.fittingHeight == whole
        && outline.header.isAccessibilityExpanded())
    context.check("the first heading is being read", outline.current == 0)
    click(outline.table, 1)
    try await test.editor.until { outline.topLine == 61 }
    context.check("a click goes to the heading", chosen == [61] && outline.topLine == 61 && outline.current == 1, "\(chosen) \(outline.topLine)")
    try await test.editor.page("document.querySelector('.cm-scroller').scrollTop = 200; return ''")
    try await test.editor.until { outline.current == 0 }
    context.check("scrolling moves the mark", outline.current == 0, "\(outline.topLine)")
    outline.table.selectRowIndexes([2], byExtendingSelection: false)
    outline.table.keyDown(with: key(36, in: test.window))
    try await test.editor.until { outline.topLine > 61 }
    context.check("Return goes to the last heading, which stays marked though it can't get to the top",
                  chosen == [61, 122] && outline.current == 2, "\(outline.topLine)")
    outline.setFrameSize(NSSize(width: 240, height: 60))
    outline.topLine = 0
    outline.topLine = 122
    let row = outline.table.rect(ofRow: 2)
    context.check("in little room the list scrolls to the heading being read",
                  scroll.frame.height == 30 && outline.table.visibleRect.contains(row), "\(outline.table.visibleRect)")
    outline.headings = []
    context.check("without headings nothing is marked", outline.current == nil && outline.table.numberOfRows == 0)
    outline.headings = (0..<3).map { Heading(level: 2, text: "\($0)", line: 500 + $0) }
    context.check("before the first heading nothing is marked", outline.current == nil)
}

// MARK: - Open by name

/// Answers when told to, in any order.
private final class SlowFinder: Sendable {
    private let waiting = Mutex<[String: [CheckedContinuation<[URL], Never>]]>([:])
    func find(_ query: String) async -> [URL] {
        await withCheckedContinuation { next in waiting.withLock { $0[query, default: []].append(next) } }
    }
    func isAsked(_ query: String) -> Bool { waiting.withLock { $0[query] != nil } }
    func answer(_ query: String, _ files: [URL]) { waiting.withLock { $0.removeValue(forKey: query) }?.forEach { $0.resume(returning: files) } }
}

/// A folder that takes forever to read.
private final class Scanning: Sendable {
    enum State { case waiting, running, cancelled }
    private let current = Mutex(State.waiting)
    var state: State { current.withLock { $0 } }
    func run() async {
        current.withLock { $0 = .running }
        try? await Task.sleep(for: .seconds(8))
        if Task.isCancelled { current.withLock { $0 = .cancelled } }
    }
}

@MainActor private func wait(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    return condition()
}

@MainActor private func type(_ text: String, into panel: OpenByNamePanel) {
    panel.field.stringValue = text
    panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.field))
}

@MainActor private func checkOpenByName(_ context: SelfTestContext) async throws {
    let manager = FileManager.default
    let base = FileID(context.supportDirectory).url.appending(path: "finding", directoryHint: .isDirectory)
    let root = base.appending(path: "docs", directoryHint: .isDirectory), guides = root.appending(path: "guides")
    try manager.createDirectory(at: guides, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: base) }
    let setup = guides.appending(path: "getting-started.md"), readme = root.appending(path: "README.md")
    let outside = base.appending(path: "outside.md")
    for file in [setup, readme, outside, root.appending(path: "guide.md")] { try Data("x".utf8).write(to: file) }

    let window = QuietWindow(contentRect: NSRect(x: 80, y: 80, width: 420, height: 320), styleMask: .borderless,
                             backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = FlippedView(frame: window.contentView!.bounds)
    window.orderBack(nil)
    defer { window.close() }
    var opened: [String] = [], closes = 0
    func connect(_ panel: OpenByNamePanel) {
        window.contentView!.subviews = [panel]
        panel.onResize = { [unowned panel] in panel.frame = NSRect(panel: panel.fittingSize, in: window.contentView!.bounds) }
        panel.onOpen = { opened.append($0.url.lastPathComponent + ($1 ? " in a new window" : "")) }
        panel.onClose = { closes += 1 }
        panel.start()
    }

    let panel = OpenByNamePanel(folder: root, search: NameSearch(root: root))
    connect(panel)
    context.check("⌘P puts the keyboard into the field", panel.field.currentEditor() != nil && panel.frame.height == 40)
    type("gs", into: panel)
    context.check("a part of the name finds the file", try await wait { panel.highlighted == setup }, "\(panel.files)")
    context.check("the panel stays inside a small window",
                  window.contentView!.bounds.contains(panel.frame) && panel.frame.width == 404, "\(panel.frame)")
    let row = panel.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FoundFileView
    context.check("VoiceOver hears name and folder", row?.accessibilityLabel() == "getting-started.md, guides", row?.accessibilityLabel() ?? "")
    press(panel.field, #selector(NSResponder.insertNewline), in: panel)
    context.check("Return opens it", try await wait { opened == ["getting-started.md"] } && closes == 1, "\(opened)")

    panel.start()
    type("g", into: panel)
    _ = try await wait { panel.files.count == 2 }
    let first = panel.highlighted
    press(panel.field, #selector(NSResponder.moveDown), in: panel)
    let second = panel.highlighted
    press(panel.field, #selector(NSResponder.moveDown), in: panel)
    context.check("the arrows go around", first != second && panel.highlighted == first)
    context.check("⌘-Return is taken", panel.performKeyEquivalent(with: key(36, .command, in: window)))
    context.check("and opens in a new window", try await wait { opened.count == 2 } && opened[1].hasSuffix(" in a new window"), "\(opened)")

    panel.start()
    type("readme", into: panel)
    _ = try await wait { panel.highlighted == readme }
    try manager.removeItem(at: readme)
    press(panel.field, #selector(NSResponder.insertNewline), in: panel)
    context.check("a file deleted meanwhile is not opened", try await wait { panel.gone == [readme] } && opened.count == 2 && closes == 2)
    press(panel.field, #selector(NSResponder.cancelOperation), in: panel)
    context.check("Escape closes", closes == 3)

    let finder = SlowFinder()
    let slow = OpenByNamePanel(folder: root, find: { await finder.find($0) }, refresh: {})
    connect(slow)
    type("a", into: slow)
    _ = try await wait { finder.isAsked("a") }
    type("ab", into: slow)
    _ = try await wait { finder.isAsked("ab") }
    finder.answer("ab", [outside])
    context.check("a file outside the folder is listed", try await wait { slow.files == [outside] })
    finder.answer("a", [setup])
    try await Task.sleep(for: .milliseconds(50))
    context.check("an answer that comes too late is dropped", slow.files == [outside], "\(slow.files)")
    press(slow.field, #selector(NSResponder.insertNewline), in: slow)
    slow.close()
    try await Task.sleep(for: .milliseconds(50))
    context.check("closing takes a choice back that is still being looked at", opened.count == 2, "\(opened)")

    let scanning = Scanning()
    let leaving = OpenByNamePanel(folder: root, find: { _ in [] }, refresh: { await scanning.run() })
    connect(leaving)
    _ = try await wait { scanning.state == .running }
    leaving.close()
    context.check("closing ends the reading of the folder", try await wait { scanning.state == .cancelled }, "\(scanning.state)")
    connect(slow)

    type("ab", into: slow)
    _ = try await wait { finder.isAsked("ab") }
    finder.answer("ab", [outside])
    _ = try await wait { slow.files == [outside] }
    type("s", into: slow)
    _ = try await wait { finder.isAsked("s") }
    press(slow.field, #selector(NSResponder.insertNewline), in: slow)
    try await Task.sleep(for: .milliseconds(50))
    context.check("Return right after typing opens nothing of the list before", opened.count == 2, "\(opened)")
    finder.answer("s", [setup])
    context.check("but what was typed", try await wait { opened.last == "getting-started.md" && opened.count == 3 }, "\(opened)")
}

// MARK: - Switcher

@MainActor private func listed(_ path: String, changed: Bool = false) -> ListedFile {
    let url = URL(filePath: "/tmp/mid-finding-test/" + path)
    return ListedFile(file: FileID(url), name: url.lastPathComponent,
                      folder: url.deletingLastPathComponent().lastPathComponent, isChanged: changed, isFront: false)
}

@MainActor private func checkSwitcher(_ context: SelfTestContext) async throws {
    let window = QuietWindow(contentRect: NSRect(x: 80, y: 80, width: 420, height: 320), styleMask: .borderless,
                             backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.orderBack(nil)
    defer { window.close() }
    // From a real strip, with the second and third file in one pile.
    var strip = TabStrip()
    let names = ["docs/a.md", "docs/b.md", "work/c.md", "docs/d.md"].map { listed($0) }
    for name in names { strip.open(name.file, permanent: true) }
    strip.pile(file: names[2].file, onto: strip.items.first { $0.files.contains(names[1].file) }!.id)
    strip.select(file: names[3].file)
    let files = strip.recent.map { file in names.first { $0.file == file }! }

    let switcher = Switcher(delay: 0.1)
    switcher.host = window.contentView
    switcher.files = { files }
    var opened: [FileID] = []
    switcher.onOpen = { opened.append($0) }
    func tab(_ modifiers: NSEvent.ModifierFlags = .control) -> Bool { switcher.handle(key(48, modifiers, in: window)) }
    func release() { _ = switcher.handle(key(59, [], .flagsChanged, in: window)) }

    context.check("a plain Tab is left alone", !tab([]) && switcher.selected == nil)
    context.check("⌃Tab is taken", tab())
    context.check("without a flash of the panel", switcher.panel == nil)
    release()
    context.check("a quick one goes to the last file", opened == [files[1].file] && switcher.panel == nil)
    try await Task.sleep(for: .milliseconds(200))
    context.check("and no panel comes later", switcher.panel == nil)

    _ = tab()
    context.check("holding ⌃ shows the panel", try await wait { switcher.panel != nil })
    context.check("with all files, piled ones included", switcher.panel?.rows.map(\.file.file) == strip.recent && strip.recent.count == 4)
    context.check("inside the window", window.contentView!.bounds.contains(switcher.panel?.frame ?? .infinite))
    _ = tab()
    _ = tab([.control, .shift])
    _ = tab([.control, .shift])
    _ = tab([.control, .shift])
    context.check("Tab and ⇧Tab walk around", switcher.selected == 3 && switcher.panel?.rows[3].isSelected == true, "\(switcher.selected ?? -1)")
    release()
    context.check("letting go opens the choice", opened.last == files[3].file && opened.count == 2 && switcher.panel == nil)

    _ = tab()
    context.check("Escape is taken", switcher.handle(key(53, .control, in: window)))
    release()
    context.check("and cancels", opened.count == 2 && switcher.selected == nil)
    context.check("afterwards Escape is left alone", !switcher.handle(key(53, in: window)))

    _ = tab()
    _ = try await wait { switcher.panel != nil }
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    context.check("losing the app ends it", switcher.panel == nil && switcher.selected == nil)
    release()
    context.check("without a choice", opened.count == 2)
    _ = tab()
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    try await Task.sleep(for: .milliseconds(200))
    context.check("losing the window, too, before the panel is there", switcher.panel == nil && switcher.selected == nil)

    _ = tab()
    _ = tab()
    // ⌃ is held, which makes other clicks open a menu.
    if let row = switcher.panel?.rows[2] {
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].map {
            NSEvent.mouseEvent(with: $0, location: point, modifierFlags: .control,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        for event in events where !switcher.handle(event) { window.sendEvent(event) }
    }
    context.check("a click opens a file", opened.last == files[2].file && opened.count == 3 && switcher.panel == nil)
    _ = tab()
    switcher.files = { [files[0], files[2]] }
    release()
    context.check("a file closed meanwhile is not opened", opened.count == 3 && switcher.selected == nil, "\(opened.count)")
    switcher.files = { [files[0]] }
    context.check("with a single file nothing happens", tab() && switcher.selected == nil)
    switcher.files = { (0..<30).map { listed("many/file \($0).md") } }
    _ = tab()
    _ = tab([.control, .shift])
    _ = tab([.control, .shift])
    let last = switcher.panel?.rows.last
    context.check("a long list scrolls to the choice", last?.isSelected == true && last.map { $0.visibleRect.contains($0.bounds) } == true
        && window.contentView!.bounds.contains(switcher.panel?.frame ?? .infinite),
                  "\(switcher.panel?.frame ?? .zero)")
    switcher.cancel()
}

// MARK: - Pictures

private final class Paper: FlippedView {
    private let color: NSColor

    init(_ color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }
}

/// Drawn by the views themselves; nothing on the screen is captured.
@MainActor private func savePictures(_ context: SelfTestContext) async throws {
    let folder = context.supportDirectory.appending(path: "pictures")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var saved = 0
    for width in [640, 420] as [CGFloat] {
        let window = QuietWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: 340), styleMask: .borderless,
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = Paper(.textBackgroundColor)
        content.frame = window.contentView!.bounds
        window.contentView = content
        window.orderBack(nil)
        defer { window.close() }
        func save(_ name: String) throws {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                window.displayIfNeeded()
                let image = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: Int(content.bounds.height) * 2,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0)!
                image.size = content.bounds.size
                content.cacheDisplay(in: content.bounds, to: image)
                try image.representation(using: .png, properties: [:])!
                    .write(to: folder.appending(path: "finding-\(name)-\(Int(width))-\(look).png"))
                saved += 1
            }
        }

        let bar = FindBar()
        bar.canReplace = true
        bar.frame = NSRect(x: 0, y: 0, width: width, height: bar.fittingHeight)
        content.subviews = [bar]
        var search = 0
        bar.send = { if case .search(let number, _, _) = $0 { search = number } }
        bar.field.stringValue = "installer"
        bar.matchCase.performClick(nil)
        bar.replacement.stringValue = "setup"
        bar.show(FindReport(search: search, count: 41, current: 3))
        try save("bar-contents")
        bar.canReplace = false
        bar.setFrameSize(NSSize(width: width, height: bar.fittingHeight))
        bar.show(FindReport(search: search, state: .stopped))
        try save("bar-preview")

        let root = URL(filePath: "/tmp/mid-finding-test/docs", directoryHint: .isDirectory)
        let found = ["guides/setup.md", "guides/advanced/settings and preferences for large teams.md", "notes/reset.txt",
                     "setup/index.md"].map { root.appending(path: $0) }
        let panel = OpenByNamePanel(folder: root, find: { _ in found }, refresh: {})
        type("set", into: panel)
        _ = try await wait { panel.files == found }
        panel.frame = NSRect(panel: panel.fittingSize, in: content.bounds)
        content.subviews = [panel]
        try save("open-by-name")

        let switcher = Switcher(delay: 0)
        switcher.host = content
        content.subviews = []
        switcher.files = {
            [listed("docs/README.md"), listed("guides/setup.md", changed: true), listed("Quarterly planning/A rather long name for a file.md"),
             listed("work/plan.txt")]
        }
        for _ in 0..<2 { _ = switcher.handle(key(48, .control, in: window)) }
        try save("switcher")
        switcher.cancel()

        let outline = OutlineView()
        outline.headings = [Heading(level: 1, text: "Setup", line: 0), Heading(level: 2, text: "Requirements", line: 4),
                            Heading(level: 3, text: "Memory and disk space on older machines", line: 9), Heading(level: 2, text: "Installing", line: 20)]
        outline.topLine = 6
        let sidebar = Paper(.windowBackgroundColor)
        sidebar.frame = NSRect(x: 0, y: 0, width: 240, height: content.bounds.height)
        content.subviews = [sidebar, outline]
        for (name, room) in [("outline", CGFloat.infinity), ("outline-short", 92), ("outline-collapsed", .infinity)] {
            outline.isCollapsed = name == "outline-collapsed"
            let height = min(outline.fittingHeight, room)
            outline.frame = NSRect(x: 0, y: content.bounds.height - height, width: 240, height: height)
            try save(name)
        }
    }
    context.check("pictures are drawn", saved == 28, "\(saved)")
}
