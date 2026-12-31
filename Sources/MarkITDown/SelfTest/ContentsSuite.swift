import AppKit
import MarkITDownCore
import WebKit

extension SelfTestSuite {
    /// The plain text editor in a real web view: what is typed there and what the app keeps are the same.
    static let contents = SelfTestSuite(name: "contents") { context in
        // On for this process only, so that the page has something to resist whatever this Mac is set to.
        UserDefaults.standard.register(defaults: [
            "WebAutomaticQuoteSubstitutionEnabled": true, "WebAutomaticDashSubstitutionEnabled": true,
            "WebAutomaticTextReplacementEnabled": true, "WebAutomaticSpellingCorrectionEnabled": true,
            "WebContinuousSpellCheckingEnabled": true,
        ])
        let editor = TestEditor()
        defer { editor.window.close() }

        try await checkTyping(context, editor)
        try await checkRandomInput(context, editor)
        try await checkRandomSteps(context, editor)
        try await checkInputMethod(context, editor)
        try await checkReadOnly(context, editor)
        try await checkDrops(context, editor)
        try await checkSwitching(context, editor)
        try await checkReadingPlace(context, editor)
        try await checkLateWindow(context)
        try await checkClosedWindow(context)
        try await checkReload(context, editor)
        try await checkLongLine(context, editor)
        try await checkLongLines(context, editor)
        try await checkLargeFile(context, editor)
        try await checkLooks(context, editor)
    }
}

@MainActor private func checkTyping(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let original = "a\r\nb\n\u{0}\u{2028}\u{FEFF}é\r"
    let (file, mirror) = try await editor.open(original)
    context.check("page has the text it was given", units(try await editor.bridge.text(file)) == units(mirror.buffer.text))
    editor.type("👋")
    var version = try await editor.settled(file)
    context.check("typing an emoji reaches the app", try mirror.buffer.encoded() == Data(("👋" + original).utf8), "\(units(mirror.buffer.text))")
    context.check("typing is one version", version == 1 && mirror.version == 1, "\(version)")
    try await editor.bridge.command("undo")
    version = try await editor.settled(file)
    context.check("undo brings the same bytes back", try mirror.buffer.encoded() == Data(original.utf8), "version \(version)")
    try await editor.bridge.command("redo")
    version = try await editor.settled(file)
    context.check("redo", try mirror.buffer.encoded() == Data(("👋" + original).utf8), "version \(version)")
    context.check("app and page agree", units(try await editor.bridge.text(file)) == units(mirror.buffer.text))
    do {
        try await editor.bridge.command("nope")
        context.check("an unknown command is refused", false)
    } catch {
        context.check("an unknown command is refused", error as? EditorBridge.Failure == .page("Error: unknown command nope"), "\(error)")
    }

    // The page's policy has no frames, so this is what a hole in it would look like.
    let posted = try await editor.page("""
        const frame = document.createElement('iframe');
        document.body.append(frame);
        try { frame.contentWindow.webkit.messageHandlers.mid.postMessage({ type: 'ready' }); return 'posted' }
        catch (error) { return String(error) }
        finally { frame.remove() }
        """)
    _ = try await editor.settled(file)
    context.check("a message from a frame is ignored", posted == "posted" && !editor.messages.contains(.ready), posted)

    let (plain, copy) = try await editor.open("")
    for character in "\"it's\" -- (c) teh ... " { editor.type(String(character)) }
    _ = try await editor.settled(plain)
    context.check("nothing typed is replaced", copy.buffer.text == "\"it's\" -- (c) teh ... ", copy.buffer.text)
    editor.press("\r", code: 36)
    editor.press("\t", code: 48)
    _ = try await editor.settled(plain)
    editor.type("ab")
    // Text and keys go to the page on separate ways, so a key could overtake the text.
    _ = try await editor.settled(plain)
    editor.press("\u{7F}", code: 51)
    _ = try await editor.settled(plain)
    context.check("Return, Tab and Delete", copy.buffer.text.hasSuffix("... \n\ta"), copy.buffer.text.debugDescription)
    editor.press("z", code: 6, .command)
    _ = try await editor.settled(plain)
    context.check("Command-Z undoes", !copy.buffer.text.hasSuffix("\ta"), copy.buffer.text.debugDescription)

    try await editor.bridge.command("selectAll")
    try await editor.page(pasteScript, ["text": "x\r\ny\rz"])
    _ = try await editor.settled(plain)
    context.check("pasted line ends become \\n", units(copy.buffer.text) == units("x\ny\nz"), copy.buffer.text.debugDescription)
}

/// The same numbers again for the same seed. A failing check prints it, and SEED=… on the command line sets it.
private struct SeededRandom {
    let seed = ProcessInfo.processInfo.environment["SEED"].flatMap(UInt64.init) ?? UInt64(Date().timeIntervalSince1970)
    private lazy var state = seed

    mutating func below(_ limit: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 33) % limit
    }
}

/// Every step is compared: edits anywhere, inside emoji too, undo, redo and reloads, in a file that mixes line ends.
@MainActor private func checkRandomSteps(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("one\r\ntwo 😀😁\nthree\r👩‍💻\r\n")
    var random = SeededRandom()
    let inserts = ["x", "é", "😀", "😁", "🈁", "👩‍💻", "\n", "\r\n", "\r", ""]
    // Fewer than a thorough run needs, which STEPS=2000 on the command line asks for.
    let steps = ProcessInfo.processInfo.environment["STEPS"].flatMap(Int.init) ?? 300
    var reloads = 0, asked = 0
    try await editor.page("""
        const mid = window.mid;
        window.textCalls = 0;
        window.mid = { ...mid, text: id => { window.textCalls++; return mid.text(id) } };
        """)
    for step in 1...steps {
        let failed = "SEED=\(random.seed), step \(step)"
        switch random.below(10) {
        case 0...5:
            let text = (0...random.below(3)).map { _ in inserts[random.below(inserts.count)] }.joined()
            try await editor.page("""
                const lines = document.querySelectorAll('.cm-line');
                const place = ([line, offset]) => {
                  const node = document.createTreeWalker(lines[line % lines.length], NodeFilter.SHOW_TEXT).nextNode();
                  return node ? [node, offset % (node.length + 1)] : [lines[line % lines.length], 0];
                };
                getSelection().setBaseAndExtent(...place(from), ...place(to));
                if (text) {
                  const data = new DataTransfer();
                  data.setData('text/plain', text);
                  document.querySelector('.cm-content').dispatchEvent(
                    new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
                } else document.execCommand('delete');
                """, ["text": text, "from": [random.below(50), random.below(50)], "to": [random.below(50), random.below(50)]])
        case 6, 7: try await editor.bridge.command("undo")
        case 8: try await editor.bridge.command("redo")
        default:
            // What another program made of the page's text, line ends included. Half the time it has only added
            // something, which keeps the undo history.
            var text = Array(try await editor.bridge.text(file))
            asked += 1
            let at = random.below(text.count + 1)
            let insert = inserts[random.below(inserts.count)].replacing(/\r\n?/, with: "\n")
            text.replaceSubrange(at..<min(text.count, at + random.below(2) * random.below(4)), with: insert)
            let disk = Data(withRandomLineEnds(String(text), &random).utf8)
            let version = try await editor.bridge.flush(file)
            guard try await editor.bridge.reload(file, with: try TextBuffer(data: disk), ifStill: version) else { continue }
            let saved = try mirror.buffer.encoded()
            guard saved == disk else {
                return context.check("random steps: a reload leaves the bytes of the disk", false, "\(failed), \(saved as NSData) \(disk as NSData)")
            }
            reloads += 1
        }
        let version = try await editor.bridge.flush(file)
        let page = try await editor.bridge.text(file)
        asked += 1
        let readBack = try TextBuffer(data: mirror.buffer.encoded()).text
        if units(page) != units(mirror.buffer.text) || units(page) != units(readBack) || version != mirror.version {
            return context.check("random steps: page, app and saved bytes hold the same text", false, """
                \(failed), \(page.debugDescription) \(mirror.buffer.text.debugDescription) \(readBack.debugDescription)
                """)
        }
    }
    // Any call that this test did not make came from the bridge repairing an edit that was wrong.
    let calls = try await editor.page("return String(window.textCalls)")
    context.check("random steps: page, app and saved bytes hold the same text", mirror.version > steps / 2 && reloads > steps / 30,
                  "SEED=\(random.seed), \(steps) steps, \(reloads) reloads, version \(mirror.version)")
    context.check("random steps: no edit had to be repaired", calls == "\(asked)", "\(calls) for \(asked)")
}

private func withRandomLineEnds(_ text: String, _ random: inout SeededRandom) -> String {
    var result = "", end = ""
    for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        if index > 0 { result += end }
        result += line
        // After "\r" and an empty line, "\n" would not be a line end of its own.
        end = line.isEmpty && end == "\r" ? "\r" : ["\n", "\r\n", "\r"][random.below(3)]
    }
    return result
}

/// Fast typing, deleting and undoing, with nothing in between that would let the two sides catch up.
@MainActor private func checkRandomInput(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("one\r\ntwo 😀😁\nthree\r\r\nمرحبا\n")
    var random = SeededRandom()
    let texts = ["a", "é", "e\u{301}", "😀", "😁", "👩‍💻", "ب", " ", "漢字"]
    for round in 1...8 {
        for _ in 0..<40 {
            switch random.below(12) {
            case 0...4: editor.type(texts[random.below(texts.count)])
            case 5: editor.press("\r", code: 36)
            case 6, 7: editor.press("\u{7F}", code: 51)
            case 8: editor.press("\u{F702}", code: 123, .shift)
            case 9: editor.press(random.below(2) == 0 ? "\u{F703}" : "\u{F701}", code: random.below(2) == 0 ? 124 : 125)
            case 10: editor.press("z", code: 6, .command)
            default: editor.press("z", code: 6, [.command, .shift])
            }
        }
        _ = try await editor.settled(file)
        let page = try await editor.bridge.text(file)
        let seen = try await editor.page("""
            return [...document.querySelectorAll('.cm-line')].map(line => line.textContent).join('\\n')
            """)
        let same = units(page) == units(mirror.buffer.text) && units(seen) == units(page)
        if !same || round == 8 {
            context.check("random input: screen, page and app hold the same text", same,
                          "SEED=\(random.seed), round \(round), version \(mirror.version), \(page.debugDescription)")
        }
        if !same { return }
    }
}

@MainActor private func checkInputMethod(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("ab\r\n")
    let none = NSRange(location: NSNotFound, length: 0)
    editor.input.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
    editor.input.setMarkedText("かん", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
    let start = ContinuousClock.now
    _ = try await editor.settled(file)
    let took = ContinuousClock.now - start
    context.check("flush during a composition has its text", mirror.buffer.text == "かんab\n", mirror.buffer.text.debugDescription)
    context.check("flush during a composition does not wait", took < .seconds(1), "\(took)")
    editor.type("漢")
    _ = try await editor.settled(file)
    context.check("the composed text replaces it", try mirror.buffer.encoded() == Data("漢ab\r\n".utf8), mirror.buffer.text.debugDescription)
}

@MainActor private func checkReadOnly(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("read me", view: ViewState(readOnly: true))
    editor.type("x")
    editor.press("\r", code: 36)
    editor.press("\t", code: 48)
    editor.press("\u{7F}", code: 51)
    try await editor.page(pasteScript, ["text": "x"])
    try await editor.bridge.command("selectAll")
    try await editor.bridge.command("undo")
    let copied = try await editor.page("""
        const content = document.querySelector('.cm-content');
        const send = type => {
          const event = new ClipboardEvent(type, { clipboardData: new DataTransfer(), bubbles: true, cancelable: true });
          content.dispatchEvent(event);
          return event.clipboardData.getData('text/plain');
        };
        send('cut');
        const data = new DataTransfer();
        data.setData('text/plain', 'dropped');
        const { left, top } = content.getBoundingClientRect();
        const drop = new DragEvent('drop', { clientX: left + 30, clientY: top + 20, bubbles: true, cancelable: true });
        Object.defineProperty(drop, 'dataTransfer', { value: data });
        content.dispatchEvent(drop);
        return send('copy');
        """)
    let version = try await editor.settled(file)
    let edits = editor.messages.filter { if case .edit = $0 { true } else { false } }
    context.check("a read-only file takes no input", version == 0 && edits.isEmpty && mirror.version == 0, "\(editor.messages)")
    context.check("and still shows its text", try await editor.page("return document.querySelector('.cm-line').textContent") == "read me")
    context.check("and can be selected and copied", copied == "read me", copied)

    try await editor.bridge.setReadOnly(file, false)
    editor.type("x")
    _ = try await editor.settled(file)
    context.check("it takes input once it is not read-only any more", mirror.buffer.text == "x", mirror.buffer.text)
    try await editor.bridge.setReadOnly(file, true)
    editor.type("y")
    editor.press("z", code: 6, .command)
    _ = try await editor.settled(file)
    let state = try await editor.bridge.view(file)
    context.check("and none after that", mirror.buffer.text == "x" && state.readOnly, "\(mirror.buffer.text) \(state)")
}

/// The app opens dropped files itself, so the page must not put their content into the text.
@MainActor private func checkDrops(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("one\ntwo", view: ViewState(anchor: 7, head: 4))
    let report = try await editor.page("""
        const content = document.querySelector('.cm-content'), gutter = document.querySelector('.cm-gutters');
        const box = content.getBoundingClientRect(), wrong = [];
        // The page may not change what a made-up DataTransfer says, so a plain object takes its place for that.
        const send = (type, target, x, y, transfer) => {
          const event = new DragEvent(type, { clientX: x, clientY: y, bubbles: true, cancelable: true });
          Object.defineProperty(event, 'dataTransfer', { value: transfer });
          target.dispatchEvent(event);
          return event.defaultPrevented;
        };
        const files = new DataTransfer();
        files.items.add(new File(['FROM A FILE'], 'a.txt', { type: 'text/plain' }));
        for (const [name, target, x, y] of [
          ['text', content.querySelector('.cm-line'), box.left + 20, box.top + 20],
          ['gutter', gutter, gutter.getBoundingClientRect().right - 5, box.top + 20],
          ['margin', document.querySelector('.cm-scroller'), box.right + 5, box.top + 20],
          ['page', document.body, 5, 5],
        ]) {
          const said = { types: ['Files'], dropEffect: 'copy', files: [], items: [], getData: () => '' };
          if (!send('dragover', target, x, y, said) || said.dropEffect !== 'none') wrong.push(`dragover ${name}`);
          if (!send('drop', target, x, y, files)) wrong.push(`drop ${name}`);
        }
        const data = new DataTransfer();
        data.items.add(new File(['FROM A FILE'], 'a.txt', { type: 'text/plain' }));
        content.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        await new Promise(done => setTimeout(done, 200));
        return wrong.join(', ');
        """)
    _ = try await editor.settled(file)
    context.check("dropped files are refused everywhere", report.isEmpty, report)
    context.check("dropped and pasted files change nothing", mirror.version == 0, mirror.buffer.text.debugDescription)

    try await editor.page("""
        const content = document.querySelector('.cm-content'), { left, top } = content.getBoundingClientRect();
        const data = new DataTransfer();
        data.setData('text/plain', 'dropped ');
        const event = new DragEvent('drop', { clientX: left + 17, clientY: top + 25, bubbles: true, cancelable: true });
        Object.defineProperty(event, 'dataTransfer', { value: data });
        content.dispatchEvent(event);
        """)
    _ = try await editor.settled(file)
    context.check("dropped text goes where it is dropped", mirror.buffer.text == "dropped one\ntwo", mirror.buffer.text.debugDescription)
    editor.press("\u{F701}", code: 125, .command)
    _ = try await editor.settled(file)
    // What a word processor copies: the text, and a picture of it.
    try await editor.page("""
        const data = new DataTransfer();
        data.setData('text/plain', '!');
        data.items.add(new File([''], 'image.png', { type: 'image/png' }));
        document.querySelector('.cm-content').dispatchEvent(
          new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
        """)
    _ = try await editor.settled(file)
    context.check("text that comes with a picture is pasted", mirror.buffer.text == "dropped one\ntwo!", mirror.buffer.text.debugDescription)
}

@MainActor private func checkSwitching(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (one, oneMirror) = try await editor.open("one")
    editor.type("1")
    _ = try await editor.settled(one)
    let before = try await editor.bridge.view(one)
    try await editor.bridge.setMode(one, .preview)
    let preview = try await editor.bridge.view(one)
    try await editor.bridge.setMode(one, .contents)
    let after = try await editor.bridge.view(one)
    context.check("the mode is kept", preview.mode == .preview)
    let version = try await editor.bridge.flush(one)
    context.check("switching modes changes nothing else", before == after && version == 1, "\(after)")

    let (two, twoMirror) = try await editor.open("two")
    editor.type("2")
    _ = try await editor.settled(two)
    try await editor.bridge.show(one)
    try await editor.bridge.command("undo")
    _ = try await editor.settled(one)
    context.check("each file has its own undo", oneMirror.buffer.text == "one" && twoMirror.buffer.text == "2two",
                  "\(oneMirror.buffer.text) \(twoMirror.buffer.text)")
    let counted = { editor.messages.contains(.stats(one, words: 1)) }
    try await editor.until(5, counted)
    context.check("the word count arrives", counted())
    try await editor.bridge.close(one)
    let shown = try await editor.page("return document.getElementById('contents').hidden ? 'nothing' : 'something'")
    context.check("closing the shown file shows nothing", shown == "nothing", shown)
}

private let paragraph = String(repeating: "Some words that make a line far longer than the window is wide. ", count: 120)

@MainActor private func checkReadingPlace(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let text = (0..<60).map { "\($0) \(paragraph)" }.joined(separator: "\n")
    let place = ViewState(anchor: 5, head: 9, topLine: 31, topOffset: 0.6)
    let (file, _) = try await editor.open(text, view: place)
    func same(_ a: ViewState, _ b: ViewState) -> Bool {
        a.topLine == b.topLine && abs(a.topOffset - b.topOffset) < 0.01 && a.anchor == b.anchor && a.head == b.head
    }
    var now = try await editor.bridge.view(file)
    context.check("the reading place is restored inside a wrapped line", same(now, place), "\(now)")
    let top = """
        const { left, top } = document.querySelector('.cm-content').parentElement.getBoundingClientRect();
        const range = document.caretRangeFromPoint(left + 200, top + 3);
        return range.startContainer.parentElement.closest('.cm-line').textContent.slice(0, 3);
        """
    let line = try await editor.page(top)
    context.check("that line really is at the top", line.hasPrefix("31 "), line)

    let (other, _) = try await editor.open("other")
    for _ in 0..<3 {
        try await editor.bridge.show(file)
        try await editor.bridge.show(other)
    }
    try await editor.bridge.show(file)
    let back = try await editor.bridge.view(file)
    context.check("switching back and forth does not move it", back == now, "\(back)")
    try await Task.sleep(for: .milliseconds(500))
    let reported = editor.messages.filter { if case .view = $0 { true } else { false } }
    context.check("showing a file is not reported as reading on", reported.isEmpty, "\(reported)")

    editor.window.setContentSize(NSSize(width: 560, height: 500))
    try await Task.sleep(for: .milliseconds(400))
    now = try await editor.bridge.view(file)
    context.check("it survives another window width", same(now, place), "\(now)")
    editor.window.setContentSize(NSSize(width: 900, height: 640))
    try await Task.sleep(for: .milliseconds(400))

    editor.forgetMessages()
    try await editor.page("document.querySelector('.cm-scroller').scrollTop += 4000")
    let views = { editor.messages.compactMap { if case .view(file, let state) = $0 { state } else { nil } } }
    try await editor.until { !views().isEmpty }
    try await Task.sleep(for: .milliseconds(500))
    now = try await editor.bridge.view(file)
    context.check("scrolling is reported once, when it has settled", views() == [now], "\(views())")
}

/// A session is restored before the window has been laid out.
@MainActor private func checkLateWindow(_ context: SelfTestContext) async throws {
    let editor = TestEditor(inWindow: false)
    defer { editor.window.close() }
    let text = (0..<60).map { "\($0) \(paragraph)" }.joined(separator: "\n")
    let (file, _) = try await editor.open(text, view: ViewState(topLine: 31, topOffset: 0.6))
    let before = try await editor.bridge.view(file)
    editor.putInWindow()
    try await Task.sleep(for: .milliseconds(400))
    let after = try await editor.bridge.view(file)
    context.check("a place set before the view has a size is kept",
                  before.topLine == 31 && after.topLine == 31 && abs(after.topOffset - 0.6) < 0.01, "\(before) \(after)")
}

@MainActor private func checkClosedWindow(_ context: SelfTestContext) async throws {
    weak var view: EditorWebView?
    weak var bridge: EditorBridge?
    weak var mirror: TextMirror?
    do {
        let editor = TestEditor()
        let (file, itsMirror) = try await editor.open("text")
        editor.type("x")
        _ = try await editor.settled(file)
        (view, bridge, mirror) = (editor.view, editor.bridge, itsMirror)
        editor.window.close()
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while view != nil || bridge != nil || mirror != nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    context.check("a closed window's page, bridge and text are freed", view == nil && bridge == nil && mirror == nil,
                  "view \(view == nil), bridge \(bridge == nil), mirror \(mirror == nil)")
}

@MainActor private func checkReload(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let lines = (0..<400).map { "\($0) line" }
    let (file, mirror) = try await editor.open(lines.joined(separator: "\n"),
                                               view: ViewState(anchor: 2_500, head: 2_500, topLine: 200, topOffset: 0.5))
    editor.type("X")
    let version = try await editor.settled(file)
    try await editor.page("document.querySelector('.cm-scroller').scrollTop = 200 * 19.5 + 26")
    let before = try await editor.bridge.view(file)
    let disk = "new first line\r\n" + mirror.buffer.text.replacingOccurrences(of: "\n", with: "\r\n")
    let edits = { editor.messages.filter { if case .edit = $0 { true } else { false } }.count }
    let sent = edits()
    let accepted = try await editor.bridge.reload(file, with: try TextBuffer(data: Data(disk.utf8)), ifStill: version)
    let after = try await editor.bridge.view(file)
    let flushed = try await editor.bridge.flush(file)
    context.check("a reload is taken over", accepted && flushed == version + 1, "\(flushed)")
    context.check("with the new line endings", try mirror.buffer.encoded() == Data(disk.utf8))
    context.check("and sends no edit", edits() == sent)
    context.check("the cursor stays in its text", after.head == before.head + 15, "\(before) \(after)")
    context.check("the reading place stays too", after.topLine == before.topLine + 1 && abs(after.topOffset - before.topOffset) < 0.1,
                  "\(before) \(after)")

    try await editor.bridge.command("undo")
    _ = try await editor.settled(file)
    let undone = disk.replacingOccurrences(of: "X", with: "")
    context.check("undo after a reload takes back only what was typed", try mirror.buffer.encoded() == Data(undone.utf8))

    editor.type("Y")
    _ = try await editor.settled(file)
    let refused = try await !editor.bridge.reload(file, with: try TextBuffer(data: Data()), ifStill: version + 1)
    context.check("a reload that would lose typing is refused", refused && mirror.buffer.text.contains("Y"))
    context.check("app and page still agree", units(try await editor.bridge.text(file)) == units(mirror.buffer.text))

    let (typed, copy) = try await editor.open("one two three", view: ViewState(anchor: 13, head: 13))
    editor.type("a")
    let first = try await editor.settled(typed)
    _ = try await editor.bridge.reload(typed, with: try TextBuffer(data: Data("zero one two threea".utf8)), ifStill: first)
    editor.type("b")
    _ = try await editor.settled(typed)
    try await editor.bridge.command("undo")
    _ = try await editor.settled(typed)
    context.check("typing before and after a reload is two undo steps", copy.buffer.text == "zero one two threea", copy.buffer.text)
    let last = try await editor.bridge.flush(typed)
    _ = try await editor.bridge.reload(typed, with: try TextBuffer(data: Data("ZERO  threE".utf8)), ifStill: last)
    try await editor.bridge.command("undo")
    try await editor.bridge.command("redo")
    let end = try await editor.settled(typed)
    context.check("a reload that takes away old text ends undo and redo",
                  copy.buffer.text == "ZERO  threE" && end == last + 1, copy.buffer.text)
}

@MainActor private func checkLongLine(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let count = 310_000
    let json = "[" + (0..<count).map(String.init).joined(separator: ",") + "]"
    let clock = ContinuousClock()
    let start = clock.now
    let (file, mirror) = try await editor.open(json)
    _ = try await editor.bridge.view(file)
    let took = clock.now - start
    context.check("2 MB in one line opens and answers view within 3 s", took < .seconds(3), "\(json.utf8.count) bytes, \(took)")
    editor.type("x")
    let typed = clock.now
    try await editor.until { mirror.version == 1 }
    context.check("and can be typed in", mirror.version == 1, "\(clock.now - typed)")
    // Typing scrolls to the cursor in the next frame, so this comes after that.
    try await editor.page("""
        for (let frame = 0; frame < 3; frame++) await new Promise(done => requestAnimationFrame(done));
        document.querySelector('.cm-scroller').scrollLeft = 5000;
        """)
    let disk = try TextBuffer(data: Data(("first\n" + mirror.buffer.text).utf8))
    let reloaded = try await editor.bridge.reload(file, with: disk, ifStill: 1)
    let left = try await editor.page("return String(document.querySelector('.cm-scroller').scrollLeft)")
    context.check("a reload keeps the place in the line too", reloaded && left == "5000", left)
    let wrapping = try await editor.page("return String(!!document.querySelector('.cm-lineWrapping'))")
    context.check("and is not wrapped", wrapping == "false", wrapping)

    // The scroll bar gets its full length only once the view has been somewhere in the middle.
    try await editor.page("""
        const scroller = document.querySelector('.cm-scroller');
        for (let frame = 0; frame < 60 && scroller.scrollWidth < 4_000_000; frame++) {
          scroller.scrollLeft = scroller.scrollWidth / 2;
          await new Promise(done => requestAnimationFrame(done));
        }
        """)
    for share in [0.9, 1, 0.8, 0] {
        // What a drag of the scroll bar does, and then what number is left of the middle of the window.
        let middle = try await editor.page("""
            const scroller = document.querySelector('.cm-scroller'), { left, width, top } = scroller.getBoundingClientRect();
            scroller.scrollLeft = scroller.scrollWidth * share;
            for (let frame = 0; frame < 8; frame++) await new Promise(done => requestAnimationFrame(done));
            const { startContainer: node, startOffset: at } = document.caretRangeFromPoint(left + width / 3, top + 45);
            if (node.nodeType !== Node.TEXT_NODE) return 'nothing';
            return /[0-9]+(?=,|$)/.exec(node.data.slice(node.data.lastIndexOf(',', at) + 1))?.[0] ?? 'nothing';
            """, ["share": share])
        let found = Int(middle).map { abs(Double($0) / Double(count) - share) < 0.1 } ?? false
        context.check("a jump to \(share) of the line shows that part of it", found, middle)
    }
}

/// Lines that are long but not as long as each other, scrolled along.
@MainActor private func checkLongLines(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    for lengths in [[20_000, 200_000], [30_000, 9_000, 60_000, 12_000]] {
        // Each number is 7 characters and says how many of them come before it.
        let line = { (length: Int) in (0..<length / 7).map { String(format: "%06d,", $0) }.joined() }
        _ = try await editor.open(lengths.map(line).joined(separator: "\n"))
        // What a drag of the scroll bar does, and then the number in the middle of the window in each line.
        let report = try await editor.page("""
            const scroller = document.querySelector('.cm-scroller'), { left, width } = scroller.getBoundingClientRect();
            const first = document.createRange(), wrong = [];
            first.setStart(document.querySelector('.cm-line').firstChild, 0);
            first.setEnd(document.querySelector('.cm-line').firstChild, 7);
            const start = first.getBoundingClientRect().left + scroller.scrollLeft, number = first.getBoundingClientRect().width;
            const widest = Math.max(...counts) * number;
            for (const share of [0.02, 0.1, 0.13, 0.3, 0.45, 0.55, 0.9, 0.999, 0.4, 0.12, 0]) {
              const target = Math.round(Math.min(widest * share, scroller.scrollWidth - scroller.clientWidth));
              scroller.scrollLeft = target;
              for (let frame = 0; frame < 6; frame++) await new Promise(done => requestAnimationFrame(done));
              if (Math.abs(scroller.scrollLeft - target) > 1) wrong.push(`${target} px became ${scroller.scrollLeft}`);
              document.querySelectorAll('.cm-line').forEach((line, index) => {
                const { top, height } = line.getBoundingClientRect(), x = left + width / 2;
                const expected = Math.floor((x + scroller.scrollLeft - start) / number);
                if (expected >= counts[index]) return;
                const { startContainer: node, startOffset: at } = document.caretRangeFromPoint(x, top + height / 2);
                const found = node.nodeType === Node.TEXT_NODE && line.contains(node)
                  ? Number(/[0-9]{6}/.exec(node.data.slice(Math.max(0, at - 7)))?.[0] ?? NaN) : NaN;
                // The widths of what is not drawn are estimates.
                if (!(Math.abs(found - expected) <= 2 + expected * 0.02)) wrong.push(`line ${index} at ${target} px: ${found}, not ${expected}`);
              });
            }
            return wrong.join('; ');
            """, ["counts": lengths.map { $0 / 7 }])
        context.check("scrolling along \(lengths.count) long lines stays put and shows their text", report.isEmpty, report)
    }
}

@MainActor private func checkLargeFile(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let text = String(repeating: "The quick brown fox — 吾輩は猫である — jumps over it.\n", count: 80_000)
    let start = ContinuousClock.now
    let (file, mirror) = try await editor.open(text)
    // While the words are being counted.
    try await Task.sleep(for: .milliseconds(320))
    var slowest = Duration.zero
    for version in 1...5 {
        let typed = ContinuousClock.now
        editor.type("x")
        try await editor.until { mirror.version == version }
        slowest = max(slowest, ContinuousClock.now - typed)
        try await Task.sleep(for: .milliseconds(310))
    }
    context.check("counting words does not hold up typing", slowest < .milliseconds(150), "slowest \(slowest)")
    let counted = { editor.messages.contains { if case .stats(file, let words) = $0 { words > 80_000 } else { false } } }
    try await editor.until(10, counted)
    context.check("a large file's words are counted", counted(), "\(text.utf8.count) bytes, \(ContinuousClock.now - start)")
}

@MainActor private func checkLooks(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    _ = try await editor.open("some text\n" + paragraph)
    let look = """
        const content = document.querySelector('.cm-content'), scroller = document.querySelector('.cm-scroller');
        const probe = document.createElement('i');
        document.body.append(probe);
        const system = color => { probe.style.color = color; return getComputedStyle(probe).color };
        const style = getComputedStyle(content), all = getComputedStyle(content.closest('.cm-editor'));
        const found = {
          caret: style.caretColor === system('-apple-system-control-accent'),
          background: all.backgroundColor === system('Canvas'), text: style.color === system('CanvasText'),
          fixed: getComputedStyle(scroller).fontFamily, numbers: !!document.querySelector('.cm-lineNumbers'),
          sideways: scroller.scrollWidth > scroller.clientWidth,
          checks: content.spellcheck + ' ' + content.getAttribute('autocorrect') + ' ' + content.getAttribute('autocapitalize'),
          margin: style.paddingRight, dark: matchMedia('(prefers-color-scheme: dark)').matches,
          column: content.clientWidth, canvas: system('Canvas'),
        };
        probe.remove();
        return JSON.stringify(found, Object.keys(found).sort());
        """
    for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
        editor.window.appearance = NSAppearance(named: name)
        try await Task.sleep(for: .milliseconds(200))
        let found = try await editor.page(look)
        let expected = ["\"caret\":true", "\"background\":true", "\"text\":true", "\"numbers\":true", "\"sideways\":false",
                        "\"checks\":\"false off off\"", "\"margin\":\"48px\"", "\"fixed\":\"ui-monospace, monospace\"", "\"dark\":\(dark)"]
        context.check("looks right in \(dark ? "dark" : "light")", expected.allSatisfy(found.contains), found)
    }
    editor.window.appearance = nil
}

/// Keeps the page busy for ever, so it belongs to the suite `hanging`.
@MainActor func checkPageEnd(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let (file, mirror) = try await editor.open("kept")
    editor.type("still ")
    _ = try await editor.settled(file)
    // Keeps the page busy, so that the call is certain to be waiting when the process goes.
    editor.view.callAsyncJavaScript("for (;;);", arguments: [:], in: nil, in: .page, completionHandler: nil)
    let waiting = Task { try await editor.bridge.flush(file) }
    try await Task.sleep(for: .milliseconds(100))
    let start = ContinuousClock.now
    guard editor.crashPage() else { return context.check("found the page's process", false) }
    do {
        _ = try await waiting.value
        context.check("a call ends when the page's process does", false)
    } catch {
        context.check("a call ends when the page's process does", error as? EditorBridge.Failure == .pageEnded,
                      "\(error) after \(ContinuousClock.now - start)")
    }
    context.check("the app still has the text", mirror.buffer.text == "still kept", mirror.buffer.text)

    editor.bridge.restart()
    try await editor.open(file, mirror)
    editor.type("!")
    let version = try await editor.settled(file)
    context.check("after reloading the page the file can be opened again", version == 1 && mirror.buffer.text == "!still kept",
                  "\(version) \(mirror.buffer.text)")
}
