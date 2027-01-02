import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

private let file = FileID(URL(filePath: "/tmp/mid-bridge-test/a.md"))
private let other = FileID(URL(filePath: "/tmp/mid-bridge-test/b.md"))
private let mixed = "one\r\ntwo\nthree\r"

/// Stands in for the page: it writes the calls down, and each test decides what comes back and when.
@MainActor private final class ScriptedPage {
    var calls: [(name: String, values: [Any])] = []
    /// What to answer a call with. Nil leaves it unanswered.
    var answer: (String, [Any]) -> Result<Any, any Error>? = { _, _ in .success(NSNull()) }
    /// Gets the way to answer calls of this name, instead of `answer` answering them.
    var held: (name: String, take: (@escaping @MainActor (Result<Any, any Error>) -> Void) -> Void)?
    var messages: [EditorMessage] = []
    let mirror: TextMirror
    private(set) var bridge: EditorBridge!

    init(_ text: String = mixed, timeout: Duration = .seconds(5)) throws {
        mirror = TextMirror(try TextBuffer(data: Data(text.utf8)))
        bridge = EditorBridge(patience: .milliseconds(50), timeout: timeout) { [unowned self] name, values, finish in
            calls.append((name, values))
            if let held, held.name == name { return held.take(finish) }
            if let result = answer(name, values) { finish(result) }
        }
        bridge.onMessage = { [unowned self] in messages.append($0) }
    }

    static func opened(_ text: String = mixed, timeout: Duration = .seconds(5)) async throws -> ScriptedPage {
        let page = try ScriptedPage(text, timeout: timeout)
        page.bridge.receive(["type": "ready"])
        try await page.bridge.open(file, page.mirror, kind: "markdown", view: ViewState(), base: "")
        page.messages = []
        return page
    }

    /// The id the page was given for the file opened last.
    var id: String { (calls.last { $0.name == "open" }?.values[0] as? [String: Any])?["id"] as? String ?? "" }

    func edit(_ version: Int, _ from: Int, _ to: Int, _ insert: String, length: Int) {
        bridge.receive(["type": "edit", "id": id, "version": version, "length": length,
                        "edits": [["from": from, "to": to, "insert": insert]]])
    }

    func saved() throws -> String { String(decoding: try mirror.buffer.encoded(), as: UTF8.self) }

    /// Lets the bridge's own tasks run until `condition` holds.
    func until(_ condition: () throws -> Bool) async throws {
        for _ in 0..<400 where try !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try condition())
    }
}

// MARK: - Messages

@Test func theSampleViewStateMeansTheSameInSwift() throws {
    let sample = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fixtures/view-state.json")
    let body = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
    let state = ViewState(mode: .preview, anchor: 12, head: 3, topLine: 2, topOffset: 0.25, readOnly: true)
    let message = EditorMessage(["type": "view", "id": "d1", "view": body]) { _ in file }
    #expect(message == .view(file, state))
    #expect(try NSDictionary(dictionary: state.forPage()) == NSDictionary(dictionary: body))
}

@Test func wellFormedMessagesAreUnderstood() {
    let edit: [String: Any] = ["type": "edit", "id": "d1", "version": 3, "length": 4.0,
                               "edits": [["from": 0, "to": 1, "insert": "é"]]]
    #expect(EditorMessage(["type": "ready"]) { _ in nil } == .ready)
    #expect(EditorMessage(edit) { $0 == "d1" ? file : nil }
        == .edit(file, version: 3, length: 4, edits: [TextEdit(from: 0, to: 1, insert: "é")]))
    #expect(EditorMessage(["type": "stats", "id": "d1", "words": 0]) { _ in file } == .stats(file, words: 0))
    #expect(EditorMessage(["type": "link", "id": "d1", "href": "a.md"]) { _ in file } == .link(file, "a.md"))
    #expect(EditorMessage(["type": "askAccess", "id": "d1", "path": "../a.png"]) { _ in file } == .askAccess(file, path: "../a.png"))
}

@Test func malformedMessagesAreDropped() {
    let edit: [String: Any] = ["type": "edit", "id": "d1", "version": 1, "length": 1,
                               "edits": [["from": 0, "to": 0, "insert": "x"]]]
    let view: [String: Any] = ["mode": "contents", "anchor": 0, "head": 0, "topLine": 0, "topOffset": 0, "readOnly": false]
    func with(_ base: [String: Any], _ key: String, _ value: Any?) -> [String: Any] {
        var copy = base
        copy[key] = value
        return copy
    }
    func viewWith(_ key: String, _ value: Any?) -> [String: Any] {
        ["type": "view", "id": "d1", "view": with(view, key, value)]
    }
    #expect(EditorMessage(edit) { _ in file } != nil)
    #expect(EditorMessage(viewWith("anchor", 1)) { _ in file } != nil)

    let malformed: [Any] = [
        "ready", 1, NSNull(), [String: Any](), ["type": "nope"], ["type": 1], ["type": "ready", "id": "d1"],
        with(edit, "id", nil), with(edit, "id", 1), with(edit, "id", "unknown"), with(edit, "extra", 1),
        with(edit, "version", nil), with(edit, "version", "1"), with(edit, "version", true), with(edit, "version", -1),
        with(edit, "version", 1.5), with(edit, "version", 1e300), with(edit, "version", Double.nan),
        with(edit, "length", Double.infinity), with(edit, "length", UInt64.max), with(edit, "edits", nil),
        with(edit, "edits", "x"), with(edit, "edits", [1]), with(edit, "edits", [["from": 0, "to": 0]]),
        with(edit, "edits", [["from": -1, "to": 0, "insert": ""]]),
        with(edit, "edits", [["from": 0, "to": 9_007_199_254_740_991, "insert": ""]]),
        with(edit, "edits", [["from": 0, "to": 0, "insert": 7]]),
        with(edit, "edits", [["from": 0, "to": 0, "insert": "", "more": 1]]),
        ["type": "stats", "id": "d1", "words": -1], ["type": "stats", "id": "d1"],
        ["type": "link", "id": "d1"], ["type": "link", "id": "d1", "href": 1], ["type": "link", "href": "a.md"],
        ["type": "link", "id": "d1", "href": "a.md", "open": true], ["type": "askAccess", "id": "d1", "path": NSNull()],
        ["type": "askAccess", "id": "d2", "path": "a.png"],
        ["type": "view", "id": "d1", "view": NSNull()], viewWith("mode", "both"), viewWith("readOnly", 1),
        viewWith("readOnly", nil), viewWith("anchor", -1), viewWith("topOffset", -0.5), viewWith("topOffset", Double.nan),
        viewWith("topOffset", true), viewWith("extra", 1),
    ]
    for body in malformed {
        #expect(EditorMessage(body) { $0 == "d1" ? file : nil } == nil, "\(body)")
    }
}

// MARK: - Calls

@MainActor @Test func callsMadeBeforeReadyWaitForItInOrder() async throws {
    let page = try ScriptedPage()
    let first = Task { try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "/base") }
    let second = Task { try await page.bridge.show(file) }
    try await Task.sleep(for: .milliseconds(30))
    #expect(page.calls.isEmpty)
    page.bridge.receive(["type": "ready"])
    try await first.value
    try await second.value
    #expect(page.calls.map(\.name) == ["open", "show"])
    #expect(page.messages == [.ready])
    let request = try #require(page.calls[0].values[0] as? [String: Any])
    #expect(request["text"] as? String == "one\ntwo\nthree\n")
    #expect(!page.id.contains("a.md"))
}

@MainActor @Test func aCallMadeRightAfterReadyDoesNotOvertakeTheWaitingOnes() async throws {
    let page = try ScriptedPage()
    let first = Task { try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "") }
    let second = Task { try await page.bridge.show(file) }
    try await Task.sleep(for: .milliseconds(30))
    page.bridge.receive(["type": "ready"])
    try await page.bridge.command("undo")
    try await first.value
    try await second.value
    #expect(page.calls.map(\.name) == ["open", "show", "command"])
}

@MainActor @Test(.timeLimit(.minutes(1))) func aCallThatGaveUpWaitingForReadyIsNotMadeLater() async throws {
    let page = try ScriptedPage(timeout: .milliseconds(50))
    await #expect(throws: EditorBridge.Failure.noAnswer) {
        try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "")
    }
    page.bridge.receive(["type": "ready"])
    #expect(page.calls.isEmpty)
}

@MainActor @Test func aPageErrorBecomesASwiftError() async throws {
    let page = try await ScriptedPage.opened()
    page.answer = { _, _ in .failure(EditorBridge.Failure.page("no")) }
    await #expect(throws: EditorBridge.Failure.page("no")) { try await page.bridge.command("nope") }
    page.answer = { _, _ in .success("not a number") }
    await #expect(throws: EditorBridge.Failure.unusableAnswer) { try await page.bridge.flush(file) }
}

@MainActor @Test func aFileThatIsNotOpenOrIsOpenAlreadyIsRefused() async throws {
    let page = try await ScriptedPage.opened()
    await #expect(throws: EditorBridge.Failure.notOpen) { try await page.bridge.flush(other) }
    await #expect(throws: EditorBridge.Failure.alreadyOpen) {
        try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "")
    }
    try await page.bridge.close(file)
    await #expect(throws: EditorBridge.Failure.notOpen) { try await page.bridge.text(file) }
    page.edit(1, 0, 0, "x", length: 15)
    #expect(page.mirror.version == 0)
}

@MainActor @Test func aFailedOpenLeavesTheFileClosed() async throws {
    let page = try ScriptedPage()
    page.bridge.receive(["type": "ready"])
    page.answer = { name, _ in name == "open" ? .failure(EditorBridge.Failure.page("no")) : .success(NSNull()) }
    await #expect(throws: EditorBridge.Failure.page("no")) {
        try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "")
    }
    #expect(page.calls.map(\.name) == ["open", "close"])
    page.answer = { _, _ in .success(NSNull()) }
    try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "")
}

@MainActor @Test func aRenameKeepsTheDocumentAndItsId() async throws {
    let page = try await ScriptedPage.opened()
    try page.bridge.rename(file, to: other)
    page.edit(1, 0, 0, "x", length: 15)
    #expect(page.messages == [.edit(other, version: 1, length: 15, edits: [TextEdit(from: 0, to: 0, insert: "x")])])
    #expect(page.calls.map(\.name) == ["open"])
    #expect(throws: EditorBridge.Failure.notOpen) { try page.bridge.rename(file, to: other) }

    let second = TextMirror(try TextBuffer(data: Data()))
    try await page.bridge.open(file, second, kind: "text", view: ViewState(), base: "")
    #expect(throws: EditorBridge.Failure.alreadyOpen) { try page.bridge.rename(file, to: other) }
}

@MainActor @Test func readOnlyGoesToThePageAsABoolean() async throws {
    let page = try await ScriptedPage.opened()
    try await page.bridge.setReadOnly(file, true)
    try await page.bridge.setReadOnly(file, false)
    #expect(page.calls.map(\.name) == ["open", "setReadOnly", "setReadOnly"])
    #expect(page.calls.dropFirst().map { $0.values[0] as? String } == [page.id, page.id])
    #expect(page.calls.dropFirst().map { $0.values[1] as? Bool } == [true, false])
    await #expect(throws: EditorBridge.Failure.notOpen) { try await page.bridge.setReadOnly(other, true) }
}

@MainActor @Test(.timeLimit(.minutes(1))) func pendingCallsEndWithThePage() async throws {
    let page = try await ScriptedPage.opened()
    page.answer = { _, _ in nil }
    let answered = Task { try await page.bridge.flush(file) }
    try await page.until { page.calls.last?.name == "flush" }
    page.bridge.pageEnded()
    await #expect(throws: EditorBridge.Failure.pageEnded) { try await answered.value }

    // A new page knows none of the files, so they can be opened in it again.
    let waiting = Task { try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "") }
    page.answer = { _, _ in .success(NSNull()) }
    page.bridge.receive(["type": "ready"])
    try await waiting.value
}

// MARK: - Edits and the mirror

@MainActor @Test func anEditReachesTheMirrorBeforeTheApp() async throws {
    let page = try await ScriptedPage.opened()
    var seen: [Int] = []
    page.bridge.onMessage = { _ in seen.append(page.mirror.version) }
    page.edit(1, 4, 7, "2", length: 12)
    #expect(try page.saved() == "one\r\n2\nthree\r")
    #expect(seen == [1])
}

/// Answers `text` with this, and everything else with nothing.
@MainActor private func answering(_ text: String, version: Int) -> (String, [Any]) -> Result<Any, any Error>? {
    { name, _ in .success(name == "text" ? ["text": text, "version": version] as [String: Any] : NSNull() as Any) }
}

@MainActor @Test(arguments: [
    (version: 2, from: 0, to: 0, length: 15),  // version 1 is missing
    (version: 1, from: 0, to: 0, length: 99),
    (version: 1, from: 90, to: 90, length: 15),
])
func aMismatchIsRepairedWithTheSmallestEdit(version: Int, from: Int, to: Int, length: Int) async throws {
    let page = try await ScriptedPage.opened()
    page.answer = answering("one\n2\nthree\n", version: 5)
    page.edit(version, from, to, "x", length: length)
    try await page.until { page.mirror.version == 5 }
    // Every line end is still as the file had it.
    #expect(try page.saved() == "one\r\n2\nthree\r")
    #expect(page.messages == [.edit(file, version: 5, length: 12, edits: [TextEdit(from: 4, to: 7, insert: "2")])])
}

@MainActor @Test func editsDuringARepairAreDroppedOrAppliedByVersion() async throws {
    let page = try await ScriptedPage.opened("ab")
    var finish: (() -> Void)?
    let bridge = EditorBridge(patience: .milliseconds(50), timeout: .seconds(5)) { name, values, done in
        page.calls.append((name, values))
        if name == "text" { finish = { done(.success(["text": "ab123", "version": 3])) } } else { done(.success(NSNull())) }
    }
    bridge.receive(["type": "ready"])
    try await bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "")
    func edit(_ version: Int, _ at: Int, _ insert: String) {
        bridge.receive(["type": "edit", "id": page.id, "version": version, "length": at + 1,
                        "edits": [["from": at, "to": at, "insert": insert]]])
    }
    edit(2, 3, "2")
    try await page.until { finish != nil }
    edit(3, 4, "3")
    edit(4, 5, "4")
    #expect(page.mirror.version == 0)
    finish?()
    try await page.until { page.mirror.version == 4 }
    #expect(try page.saved() == "ab1234")
    #expect(page.calls.filter { $0.name == "text" }.count == 1)
}

@MainActor @Test func flushWaitsForTheMirror() async throws {
    let page = try await ScriptedPage.opened("ab")
    page.answer = { name, _ in .success(name == "flush" ? 1 : NSNull() as Any) }
    let flushed = Task { try await page.bridge.flush(file) }
    try await page.until { page.calls.last?.name == "flush" }
    page.edit(1, 2, 2, "c", length: 3)
    #expect(try await flushed.value == 1)
    #expect(try page.saved() == "abc")
    #expect(!page.calls.contains { $0.name == "text" })
}

@MainActor @Test func flushFetchesTheTextWhenAnEditNeverComes() async throws {
    let page = try await ScriptedPage.opened("a\r\nb")
    page.answer = { name, _ in
        switch name {
        case "flush": .success(2)
        default: .success(["text": "a\nbc", "version": 2] as [String: Any])
        }
    }
    #expect(try await page.bridge.flush(file) == 2)
    #expect(page.mirror.version == 2)
    #expect(try page.saved() == "a\r\nbc")
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: ["flush", "text"])
func flushThrowsWhenThePageDoesNotAnswer(silent: String) async throws {
    let page = try await ScriptedPage.opened("ab", timeout: .milliseconds(100))
    page.answer = { name, _ in name == silent ? nil : .success(2) }
    await #expect(throws: EditorBridge.Failure.noAnswer) { try await page.bridge.flush(file) }
    #expect(try page.saved() == "ab")
}

@MainActor @Test func twoFlushesAtOnceBothGetTheVersion() async throws {
    let page = try await ScriptedPage.opened("ab")
    var texts = 0
    page.answer = { name, _ in
        if name == "text" { texts += 1 }
        return .success(name == "text" ? ["text": "abc", "version": 1] as [String: Any] : 1 as Any)
    }
    // The edit never comes, so both have to fetch the text.
    async let first = page.bridge.flush(file)
    async let second = page.bridge.flush(file)
    #expect(try await [first, second] == [1, 1])
    #expect(try page.saved() == "abc")
    #expect(page.messages == [.edit(file, version: 1, length: 3, edits: [TextEdit(from: 2, to: 2, insert: "c")])])
    #expect((1...2).contains(texts))
    page.edit(2, 3, 3, "d", length: 4)
    #expect(try page.saved() == "abcd")
}

/// Starts `call`, does `meanwhile` while the page has not answered `name` yet, and then answers it with `value`.
@MainActor private func during<Value: Sendable>(
    _ name: String, answeredWith value: Any, in page: ScriptedPage,
    _ call: @escaping @MainActor () async throws -> Value, _ meanwhile: () async throws -> Void
) async throws -> Result<Value, any Error> {
    var finish: ((Result<Any, any Error>) -> Void)?
    page.held = (name, { finish = $0 })
    let running = Task { try await call() }
    try await page.until { finish != nil }
    page.held = nil
    try await meanwhile()
    finish?(.success(value))
    return await running.result
}

@MainActor @Test func aRenameDuringACallGoesUnnoticed() async throws {
    let page = try await ScriptedPage.opened("ab")
    let flushed = try await during("flush", answeredWith: 1, in: page, { try await page.bridge.flush(file) }) {
        try page.bridge.rename(file, to: other)
        page.edit(1, 2, 2, "c", length: 3)
    }
    #expect(try flushed.get() == 1)
    #expect(page.messages == [.edit(other, version: 1, length: 3, edits: [TextEdit(from: 2, to: 2, insert: "c")])])

    let disk = try TextBuffer(data: Data("new".utf8))
    let reloaded = try await during("reload", answeredWith: 2, in: page, {
        try await page.bridge.reload(other, with: disk, ifStill: 1)
    }) { try page.bridge.rename(other, to: file) }
    #expect(try reloaded.get())
    #expect(try page.saved() == "new")
    #expect(page.mirror.version == 2)
}

@MainActor @Test func aFileClosedDuringACallKeepsItsMirrorAsItWas() async throws {
    for name in ["flush", "text", "reload"] {
        let page = try await ScriptedPage.opened("ab")
        let disk = try TextBuffer(data: Data("new".utf8))
        let answer: Any = name == "text" ? ["text": "abc", "version": 1] as [String: Any] : 1
        page.answer = { name, _ in .success(name == "flush" ? 1 : NSNull() as Any) }
        let result = try await during(name, answeredWith: answer, in: page, {
            if name == "reload" { _ = try await page.bridge.reload(file, with: disk, ifStill: 0) } else { _ = try await page.bridge.flush(file) }
        }) { try await page.bridge.close(file) }
        #expect(throws: EditorBridge.Failure.notOpen, "\(name)") { try result.get() }
        #expect(try page.saved() == "ab")
        #expect(page.mirror.version == 0)
        #expect(page.messages.isEmpty)
    }
}

@MainActor @Test func aFileClosedBeforeThePageIsReadyIsNotLeftOpenInIt() async throws {
    let page = try ScriptedPage()
    let opened = Task { try await page.bridge.open(file, page.mirror, kind: "text", view: ViewState(), base: "") }
    try await Task.sleep(for: .milliseconds(20))
    let closed = Task { try await page.bridge.close(file) }
    try await Task.sleep(for: .milliseconds(20))
    page.bridge.receive(["type": "ready"])
    _ = await opened.result
    try await closed.value
    #expect(page.calls.map(\.name) == ["open", "close"])
}

// MARK: - Reload

@MainActor @Test func anAcceptedReloadReplacesTheMirrorBeforeLaterEdits() async throws {
    let page = try await ScriptedPage.opened("a\nb")
    // What the owner types right after the reload arrives before the reload's own answer is handled.
    page.answer = { name, _ in
        guard name == "reload" else { return .success(NSNull()) }
        Task { @MainActor in page.edit(2, 3, 3, "!", length: 4) }
        return .success(1)
    }
    let disk = try TextBuffer(data: Data("a\r\nc".utf8))
    #expect(try await page.bridge.reload(file, with: disk, ifStill: 0))
    try await page.until { page.mirror.version == 2 }
    #expect(try page.saved() == "a\r\nc!")
    #expect(page.calls.last?.values[1] as? String == "a\nc")
    #expect(!page.calls.contains { $0.name == "text" })
}

@MainActor @Test func aRefusedReloadChangesNothing() async throws {
    let page = try await ScriptedPage.opened("a\nb")
    let disk = try TextBuffer(data: Data("c".utf8))
    #expect(try await !page.bridge.reload(file, with: disk, ifStill: 0))
    #expect(try page.saved() == "a\nb")
    #expect(page.mirror.version == 0)
    page.edit(1, 0, 0, "x", length: 4)
    #expect(try page.saved() == "xa\nb")
}

// MARK: - The controller

@MainActor private final class Observer: DocumentPageObserver {
    var events: [String] = []
    func pageChanged(_ file: FileID) { events.append("changed") }
    func pageReported(_ view: ViewState, of file: FileID) { events.append("view") }
    func pageMode(_ mode: ViewMode, of file: FileID) { events.append(mode.rawValue) }
    func pageEnded(_ page: any DocumentPage) { events.append("ended") }
}

@MainActor @Test func theControllerHearsOfEditsViewsAndTheEndOfThePage() async throws {
    let page = try await ScriptedPage.opened("abc")
    let observer = Observer()
    page.bridge.documents = observer
    page.bridge.onEnd = { observer.events.append("window") }
    page.edit(1, 0, 0, "x", length: 4)
    page.bridge.receive(["type": "view", "id": page.id, "view": try ViewState().forPage()])
    try await page.bridge.setMode(file, .preview)
    page.bridge.pageEnded()
    #expect(observer.events == ["changed", "view", "preview", "ended", "window"])
    #expect(page.bridge.hasEnded)
    page.bridge.restart()
    #expect(!page.bridge.hasEnded)
    #expect(observer.events.count == 5)
}

/// Edits wait while the app asks the page to reload. If it crashes then, they must not go with it.
@MainActor @Test func editsReportedDuringAReloadSurviveACrash() async throws {
    let page = try await ScriptedPage.opened("abc")
    page.held = ("reload", { _ in })
    let buffer = try TextBuffer(data: Data("other".utf8))
    let reloading = Task { try await page.bridge.reload(file, with: buffer, ifStill: 0) }
    try await page.until { page.calls.last?.name == "reload" }
    page.edit(1, 0, 0, "typed ", length: 9)
    page.bridge.pageEnded()
    await #expect(throws: EditorBridge.Failure.pageEnded) { try await reloading.value }
    #expect(page.mirror.buffer.text == "typed abc")
}

@Test @MainActor func theProjectsWordsAreSentOnlyWhenTheyAreOthers() async throws {
    let page = try await ScriptedPage.opened()
    var words = TeXIndex()
    words.labels = ["a"]
    try await page.bridge.setProject(file, words)
    // The same again.
    try await page.bridge.setProject(file, words)
    words.macros = ["\\R": "x"]
    try await page.bridge.setProject(file, words)
    let sent = page.calls.filter { $0.name == "setProject" }
    #expect(sent.count == 2)
    // Only what changed.
    let last = sent.last?.values.last as? [String: Any]
    #expect(last?.keys.sorted() == ["macros"])
    #expect(last?["macros"] as? [String: String] == ["\\R": "x"])
}

@Test func aRightClickedFormulaIsAMessage() {
    let file = FileID(URL(filePath: "/a.md"))
    let body: [String: Any] = ["type": "formula", "id": "d1", "latex": "$x$"]
    #expect(EditorMessage(body) { _ in file } == .formula(file, latex: "$x$"))
    #expect(EditorMessage(body.merging(["more": 1]) { a, _ in a }) { _ in file } == nil)
}
