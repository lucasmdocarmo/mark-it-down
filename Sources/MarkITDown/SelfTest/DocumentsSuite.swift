import AppKit
import MarkITDownCore

extension SelfTestSuite {
    /// The controller with a real page and real files.
    static let documents = SelfTestSuite(name: "documents") { context in
        let editor = TestEditor()
        defer { editor.window.close() }
        let controller = DocumentController(
            recovery: RecoveryStore(directory: context.supportDirectory.appending(path: "recovery")))
        let url = context.supportDirectory.appending(path: "long.md")
        let content = (0..<500).map { "line \($0)\r\n" }.joined()
        try Data(content.utf8).write(to: url)
        let file = FileID(url)
        func onDisk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

        await controller.open(file, in: editor.bridge)
        try await editor.bridge.show(file)
        editor.type("typed ")
        try await controller.save(file)
        context.check("saves what was typed just before", onDisk() == "typed " + content, String(onDisk().prefix(20)))
        context.check("is clean after saving", controller.status(file) == .clean)

        try await checkCrash(context, editor, controller, file)
        try await controller.save(file)
        context.check("saves after the crash", onDisk() == "typed unsaved again " + content, String(onDisk().prefix(30)))

        try Data(("theirs\r\n" + onDisk()).utf8).write(to: url)
        await controller.fileChangedOnDisk(file)
        let text = try await editor.bridge.text(file)
        context.check("shows what another program wrote", text.hasPrefix("theirs\ntyped unsaved again ") && controller.status(file) == .clean,
                      String(text.prefix(20)))

        var failure: (any Error)?
        editor.bridge.onEnd = {}
        let ended = editor.crashPage()
        try await editor.until { editor.bridge.hasEnded }
        do { try await controller.restore(into: editor.bridge, [file]) } catch { failure = error }
        context.check("a second crash within seconds is not followed by a third page",
                      ended && failure as? DocumentFailure == .pageKeepsEnding, "\(String(describing: failure))")
        try await controller.restore(into: editor.bridge, [file])
        let back = try await editor.bridge.text(file)
        context.check("asking once more brings it back", back == text, String(back.prefix(20)))
        try await controller.close(file)
    }
}

@MainActor private func checkCrash(
    _ context: SelfTestContext, _ editor: TestEditor, _ controller: DocumentController, _ file: FileID
) async throws {
    func reported() -> ViewState? {
        editor.messages.reversed().lazy.compactMap { if case .view(_, let view) = $0 { view } else { nil } }.first
    }
    editor.type("unsaved ")
    // Typing went in at the cursor, right behind what was typed before.
    _ = try await editor.settled(file)
    try await editor.bridge.setMode(file, .preview)
    try await editor.page("document.querySelector('.cm-scroller').scrollTop = 3000; return 'ok'")
    try await editor.until { reported().map { $0.topLine > 50 } ?? false }
    guard let before = reported() else { return context.check("the page reports its reading place", false) }

    var restored = false, failure: (any Error)?
    editor.bridge.onEnd = {
        Task {
            do {
                try await controller.restore(into: editor.bridge, [file])
                try await editor.bridge.show(file)
            } catch { failure = error }
            restored = true
        }
    }
    guard editor.crashPage() else { return context.check("found the page's process", false) }
    try await editor.until(10) { restored }
    context.check("the page is loaded again after a crash", restored && failure == nil, "\(String(describing: failure))")
    // Whatever the page does after it is shown has settled by then.
    try await Task.sleep(for: .milliseconds(500))
    let after = try await editor.bridge.view(file), text = try await editor.bridge.text(file)
    context.check("the text comes back", text.hasPrefix("typed unsaved line 0\nline 1\n"), String(text.prefix(30)))
    context.check("it still counts as unsaved", controller.unsaved() == [file])
    context.check("mode, cursor and reading place come back",
                  after.mode == .preview && before.mode == .preview && after.anchor == before.anchor && after.head == before.head
                      && after.topLine == before.topLine && abs(after.topOffset - before.topOffset) < 0.1,
                  "\(before) \(after)")
    let top = try await editor.page("""
        const box = document.querySelector('.cm-scroller').getBoundingClientRect();
        const line = document.elementFromPoint(box.left + box.width / 2, box.top + 1)?.closest('.cm-line');
        return line?.textContent ?? 'no line';
        """)
    context.check("that line is at the top of the page", top == "line \(before.topLine)", top)
    try await editor.bridge.setMode(file, .contents)
    editor.type("again ")
    _ = try await editor.settled(file)
}
