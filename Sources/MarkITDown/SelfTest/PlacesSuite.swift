import AppKit
import MarkITDownCore

extension SelfTestSuite {
    /// Input goes in at the cursor or over the selection, and nowhere else, however little of a long line is drawn.
    /// Boxes stand for the rest of a line from 4,000 characters on, and from 20,000 where lines are wrapped.
    static let places = SelfTestSuite(name: "places") { context in
        let editor = TestEditor()
        defer { editor.window.close() }
        for length in [3_000, 9_000, 60_000] { try await checkPlaces(context, editor, length: length, wrapped: false) }
        try await checkPlaces(context, editor, length: 25_000, wrapped: true)
    }
}

/// A file and what it has to hold after everything done to it so far.
@MainActor private struct Script {
    let editor: TestEditor
    let mirror: TextMirror
    var expected: [UInt16]
    var wrong: [String] = []

    /// Does something that has to replace `range`, and compares all of the text.
    mutating func step(_ name: String, _ range: Range<Int>, with text: String, _ input: () async throws -> Void) async throws {
        guard wrong.isEmpty else { return }
        expected.replaceSubrange(range, with: text.utf16)
        let version = mirror.version
        try await input()
        try await editor.until(1) { mirror.version > version }
        // WebKit may take more than one change for it.
        try await editor.until(0.3) { units(mirror.buffer.text) == expected }
        let now = units(mirror.buffer.text)
        guard now != expected else { return }
        let from = zip(now, expected).prefix { $0 == $1 }.count
        wrong.append("\(name) at \(range): first difference at \(from), \(String(decoding: now.dropFirst(from).prefix(9), as: UTF16.self).debugDescription) for \(String(decoding: expected.dropFirst(from).prefix(9), as: UTF16.self).debugDescription)")
    }
}

private let frames = "for (let i = 0; i < 2; i++) await new Promise(done => requestAnimationFrame(done));"

/// As far from the cursor as the scroll bars go.
private let scrollAway = """
    const scroller = document.querySelector('.cm-scroller');
    scroller.scrollLeft = left; scroller.scrollTop = top;
    \(frames)
    """

@MainActor private func checkPlaces(
    _ context: SelfTestContext, _ editor: TestEditor, length: Int, wrapped: Bool
) async throws {
    // In a file that is not to be wrapped, a longer line further down sees to that.
    let line = String(String(repeating: "abcdefgh ", count: length / 9 + 1).prefix(length))
    let text = "top\n" + line + "\n" + (wrapped ? "end" : String(repeating: "y", count: 50_001))
    let start = 4, end = start + length
    // Where the drawn part ends when nothing has been scrolled.
    _ = try await editor.open(text)
    let edge = try await editor.page("""
        \(frames)
        let at = 0;
        for (const node of document.querySelectorAll('.cm-line')[1].childNodes) {
          if (node.nodeName === 'DIV') break;
          at += node.textContent.length;
        }
        return String(at)
        """)
    let edges = [start + Int(edge)!, start + length / 2]
    var wrong: [String] = []

    for at in Set([start, end] + edges).sorted() where at <= end {
        for away in [false, true] {
            let (_, mirror) = try await editor.open(text, view: ViewState(anchor: at, head: at))
            var script = Script(editor: editor, mirror: mirror, expected: units(text))
            func scroll() async throws {
                guard away else { return }
                let far = at < start + length / 2 ? 10_000_000 : 0
                try await editor.page(scrollAway, ["left": far, "top": far])
            }
            try await scroll()
            try await script.step("type", at..<at, with: "z") { editor.type("z") }
            try await script.step("key", at + 1..<at + 1, with: "q") { editor.press("q", code: 12) }
            try await scroll()
            try await script.step("compose", at + 2..<at + 2, with: "か") { editor.compose("か") }
            // Longer than what CodeMirror keeps drawn on each side of the cursor.
            let long = String(repeating: "かん", count: 15)
            try await script.step("compose on", at + 2..<at + 3, with: long) { editor.compose(long) }
            try await script.step("commit", at + 2..<at + 32, with: "漢") { editor.type("漢") }
            try await scroll()
            try await script.step("delete", at + 2..<at + 3, with: "") { editor.press("\u{7F}", code: 51) }
            if at < end {
                try await script.step("forward delete", at + 2..<at + 3, with: "") { editor.press("\u{F728}", code: 117) }
            }
            try await scroll()
            try await script.step("paste", at + 2..<at + 2, with: "pasted") {
                try await editor.page(pasteScript, ["text": "pasted"])
            }
            wrong += script.wrong.map { "cursor \(at)\(away ? ", scrolled away" : ""): \($0)" }
        }
    }

    let quarter = length / 4
    for (from, to) in [(start, end), (start + 5, end - 5), (edges[0], end), (start + quarter, end - quarter), (0, text.utf16.count)] {
        for (name, away) in [("type", false), ("type", true), ("compose", false), ("compose", true), ("delete", false)] where from < to {
            // Backwards when scrolled away, which puts the head at the start.
            let view = ViewState(anchor: away ? to : from, head: away ? from : to)
            let (_, mirror) = try await editor.open(text, view: view)
            var script = Script(editor: editor, mirror: mirror, expected: units(text))
            if away { try await editor.page(scrollAway, ["left": 10_000_000, "top": 10_000_000]) }
            switch name {
            case "type":
                try await script.step(name, from..<to, with: "z") { editor.type("z") }
                try await script.step("type on", from + 1..<from + 1, with: "w") { editor.type("w") }
            case "delete":
                // For 100 ms after a composition CodeMirror takes any key for the one that ended it.
                try await Task.sleep(for: .milliseconds(110))
                try await script.step(name, from..<to, with: "") { editor.press("\u{7F}", code: 51) }
            default:
                try await script.step(name, from..<to, with: "か") { editor.compose("か") }
                try await script.step("compose on", from..<from + 1, with: "かん") { editor.compose("かん") }
                try await script.step("commit", from..<from + 2, with: "漢") { editor.type("漢") }
                try await script.step("type on", from + 1..<from + 1, with: "w") { editor.type("w") }
            }
            wrong += script.wrong.map { "selection \(from)-\(to)\(away ? ", scrolled away" : ""): \($0)" }
        }
    }
    context.check("input stays in its place in \(length) characters\(wrapped ? ", wrapped" : "")", wrong.isEmpty,
                  "\(wrong.count) wrong: \(wrong.prefix(8).joined(separator: "; "))")
}
