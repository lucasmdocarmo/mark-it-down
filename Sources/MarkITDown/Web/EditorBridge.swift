import MarkITDownCore
import WebKit

/// The app's side of one page: calls into it, checked messages out of it, and the mirrors of the files open in it.
/// The page knows each file only by an id made up here.
@MainActor final class EditorBridge: DocumentPage {
    enum Failure: Error, Equatable {
        case notOpen
        case alreadyOpen
        /// The page refused the call, with this reason.
        case page(String)
        case unusableAnswer
        case noAnswer
        /// The page crashed or was loaded anew. It has forgotten every file.
        case pageEnded
    }

    /// Calls a function of the page and hands on its answer. Nothing comes back as `NSNull`.
    typealias Caller = @MainActor (
        _ name: String, _ values: [Any], _ finish: @escaping @MainActor (Result<Any, any Error>) -> Void) -> Void

    var onMessage: (EditorMessage) -> Void = { _ in }
    /// The page crashed or was loaded anew. `DocumentController.restore` brings it back.
    var onEnd: () -> Void = {}
    weak var documents: (any DocumentPageObserver)?
    private(set) var isReady = false
    private(set) var hasEnded = false

    private let callPage: Caller
    private let reloadPage: @MainActor () -> Void
    /// How long an edit the page has made may take to get here.
    private let patience: Duration
    private let timeout: Duration
    private var files: [FileID: OpenFile] = [:]
    private var idsGiven = 0
    /// Calls made before the page was ready, in the order they were made.
    private var waitingForReady: [() -> Void] = []
    private var pending: [ObjectIdentifier: (Failure) -> Void] = [:]

    /// Only the app's own page may send messages.
    nonisolated static func accepts(isMainFrame: Bool, scheme: String, host: String) -> Bool {
        isMainFrame && scheme == "mid-app" && host == "app"
    }

    /// Has to be made in the same turn as the view, before the page runs.
    convenience init(webView: WKWebView, timeout: Duration = .seconds(10)) {
        let relay = Relay()
        webView.configuration.userContentController.add(relay, name: "mid")
        webView.navigationDelegate = relay
        self.init(timeout: timeout, reloadPage: { [weak webView] in webView?.load(EditorWebView.startRequest) }) { name, values, finish in
            webView.callAsyncJavaScript(
                "return await window.mid[name](...values) ?? null", arguments: ["name": name, "values": values],
                in: nil, in: .page
            ) { finish($0.mapError(Failure.reading)) }
        }
        relay.bridge = self
        // The view's own reference to its delegate is weak.
        self.relay = relay
    }

    private var relay: Relay?

    init(patience: Duration = .seconds(1), timeout: Duration = .seconds(10),
         reloadPage: @escaping @MainActor () -> Void = {}, callPage: @escaping Caller) {
        self.patience = patience
        self.timeout = timeout
        self.reloadPage = reloadPage
        self.callPage = callPage
    }

    // MARK: - Files

    /// From here on `mirror` follows the page's text. It must not be open anywhere else.
    func open(_ file: FileID, _ mirror: TextMirror, kind: String, view: ViewState, base: String) async throws {
        guard files[file] == nil else { throw Failure.alreadyOpen }
        idsGiven += 1
        let entry = OpenFile(id: "d\(idsGiven)", file: file, mirror: mirror)
        files[file] = entry
        do {
            let view = try view.forPage()
            mirror.replace(with: mirror.buffer, version: 0)
            let request = ["id": entry.id, "text": mirror.buffer.text, "kind": kind, "view": view, "base": base] as [String: Any]
            try await call("open", request)
        } catch {
            if files[entry.file] === entry { files[entry.file] = nil }
            // An answer that never came doesn't mean that the page didn't open it.
            if isReady { callPage("close", [entry.id]) { _ in } }
            throw error
        }
    }

    func show(_ file: FileID?) async throws {
        try await call("show", try file.map { try entry($0).id } ?? NSNull())
    }

    /// Edits not here yet are lost, and a cursor and reading place not reported yet too, so call `flush` and `view`
    /// first if they matter.
    func close(_ file: FileID) async throws {
        let entry = try entry(file)
        files[file] = nil
        try await call("close", entry.id)
    }

    /// The file moved. The page has no part in this. Close a file that had the new name first.
    func rename(_ old: FileID, to new: FileID) throws {
        let entry = try entry(old)
        guard files[new] == nil else { throw Failure.alreadyOpen }
        files[old] = nil
        files[new] = entry
        entry.file = new
    }

    func setMode(_ file: FileID, _ mode: ViewMode) async throws {
        let entry = try entry(file)
        try await call("setMode", entry.id, mode.forPage.rawValue)
        // The page reports a new reading place, but not this.
        documents?.pageMode(mode, of: entry.file)
    }

    /// Stops or allows changes by the user. Reloads go through either way.
    func setReadOnly(_ file: FileID, _ on: Bool) async throws {
        try await call("setReadOnly", try entry(file).id, on)
    }

    func view(_ file: FileID) async throws -> ViewState {
        try await call("view", try entry(file).id) { ViewState(page: $0) }
    }

    /// The page's text, which the mirror should equal.
    func text(_ file: FileID) async throws -> String {
        try await call("text", try entry(file).id) { PageText($0)?.text }
    }

    /// `argument` is what the command asks for, if anything.
    func command(_ name: String, _ argument: Any? = nil) async throws {
        try await call("command", name, argument ?? NSNull())
    }

    /// Of the file that is shown, as are the two below. What comes of it is reported as `.found`.
    func find(_ file: FileID, _ request: FindRequest) async throws {
        try await call("find", try entry(file).id, request.forPage)
    }

    func selectedText(_ file: FileID) async throws -> String {
        try await call("find", try entry(file).id, ["do": "selection"]) { $0 as? String }
    }

    /// Puts the cursor into `line`, counted from 0, and the line at the top.
    func reveal(_ file: FileID, line: Int) async throws {
        try await call("reveal", try entry(file).id, line)
    }

    /// What completion offers in a TeX file. Only the lists that the page doesn't have are sent.
    func setProject(_ file: FileID, _ words: TeXIndex) async throws {
        let entry = try entry(file)
        let last = entry.sending
        // One after the other, each compared with what the one before it got to the page.
        let sending = Task {
            _ = await last?.result
            let before = entry.words
            // Long lists: not compared on the main thread.
            let changed = try await offMain { words.changedWords(since: before) }
            if !changed.isEmpty {
                try check(entry)
                try await call("setProject", entry.id, words.forPage(changed))
            }
            entry.words = words
        }
        entry.sending = sending
        try await sending.value
    }

    /// Returns the version of the page's last change, once the mirror has it.
    func flush(_ file: FileID) async throws -> Int {
        let entry = try entry(file)
        let version = try await call("flush", entry.id) { wholeNumber($0) }
        let deadline = ContinuousClock.now + patience
        while entry.held != nil || entry.mirror.version < version, ContinuousClock.now < deadline {
            try await pause(for: entry)
        }
        try check(entry)
        if entry.held != nil || entry.mirror.version < version {
            try await holdingEdits(of: entry) { try await catchUp(entry) }
        }
        guard entry.mirror.version >= version else { throw Failure.unusableAnswer }
        return version
    }

    /// Shows what the disk has now, and puts `buffer` into the mirror. Returns false, with nothing changed, if the
    /// text is no longer at `version`, the mirror's when the app decided to do this.
    func reload(_ file: FileID, with buffer: TextBuffer, ifStill version: Int) async throws -> Bool {
        let entry = try entry(file)
        return try await holdingEdits(of: entry) {
            let answer = try await call("reload", entry.id, buffer.text, version) { answer -> Reloaded? in
                answer is NSNull ? .refused : wholeNumber(answer).map(Reloaded.version)
            }
            try check(entry)
            guard case .version(let version) = answer else { return false }
            entry.mirror.replace(with: buffer, version: version)
            return true
        }
    }

    func isOpen(_ file: FileID) -> Bool { files[file] != nil }

    /// The file that the page knows by `id`, as in the addresses of its pictures.
    func file(withID id: String) -> FileID? {
        files.values.first { $0.id == id }?.file
    }

    private func entry(_ file: FileID) throws -> OpenFile {
        guard let entry = files[file] else { throw Failure.notOpen }
        return entry
    }

    /// To be called after every wait: the file may be gone, and its mirror open in another window.
    private func check(_ entry: OpenFile) throws {
        guard files[entry.file] === entry else { throw Failure.notOpen }
    }

    // MARK: - Messages

    /// `body` comes from the page's main frame.
    func receive(_ body: Any) {
        let message = EditorMessage(body, file: file(withID:))
        switch message {
        case .ready:
            if isReady { pageEnded() }
            isReady = true
            let waiting = waitingForReady
            waitingForReady = []
            waiting.forEach { $0() }
            onMessage(.ready)
        case .edit(let file, let version, let length, let edits):
            guard let entry = files[file] else { return }
            let edit = Edit(version: version, length: length, edits: edits)
            if entry.held != nil {
                entry.held?.append(edit)
            } else if !apply(edit, to: entry) {
                repair(entry)
            }
        case .view(let file, let view):
            documents?.pageReported(view, of: file)
            onMessage(.view(file, view))
        case .stats, .found, .outline, .link, .askAccess, .formula:
            onMessage(message!)
        case nil:
            break
        }
    }

    private func apply(_ edit: Edit, to entry: OpenFile) -> Bool {
        do {
            try entry.mirror.apply(edit.edits, version: edit.version, length: edit.length)
        } catch {
            return false
        }
        documents?.pageChanged(entry.file)
        onMessage(.edit(entry.file, version: edit.version, length: edit.length, edits: edit.edits))
        return true
    }

    /// If this fails, the next edit or `flush` finds the same mismatch and tries again.
    private func repair(_ entry: OpenFile) {
        // Already now, so that the edits right behind this one don't each start a repair of their own.
        entry.held = []
        Task {
            try? await catchUp(entry)
            release(entry)
        }
    }

    /// Fetches text and version in one answer and makes the mirror equal to them.
    private func catchUp(_ entry: OpenFile) async throws {
        let page = try await call("text", entry.id) { PageText($0) }
        try check(entry)
        let edits = try entry.mirror.catchUp(to: page.text, version: page.version)
        guard !edits.isEmpty else { return }
        documents?.pageChanged(entry.file)
        onMessage(.edit(entry.file, version: page.version, length: entry.mirror.buffer.length, edits: edits))
    }

    /// Runs `work`, which sets the mirror to a version the page answers with. Edits that arrive meanwhile are
    /// applied after it, if they are newer than that.
    private func holdingEdits<Value: Sendable>(
        of entry: OpenFile, _ work: () async throws -> Value
    ) async throws -> Value {
        while entry.held != nil { try await pause(for: entry) }
        entry.held = []
        defer { release(entry) }
        return try await work()
    }

    private func release(_ entry: OpenFile) {
        let held = entry.held ?? []
        entry.held = nil
        guard files[entry.file] === entry else { return }
        for edit in held where edit.version > entry.mirror.version {
            guard apply(edit, to: entry) else { return repair(entry) }
        }
    }

    private func pause(for entry: OpenFile) async throws {
        try await Task.sleep(for: .milliseconds(5))
        try check(entry)
    }

    // MARK: - Calls

    /// Every open call ends with an error, and files can be opened again once a new page is ready.
    func pageEnded() {
        // What the page still reported is not lost with it.
        for entry in files.values {
            for edit in entry.held ?? [] where edit.version > entry.mirror.version {
                guard apply(edit, to: entry) else { break }
            }
        }
        hasEnded = true
        forgetPage()
        documents?.pageEnded(self)
        onEnd()
    }

    func restart() {
        hasEnded = false
        forgetPage()
        reloadPage()
    }

    private func forgetPage() {
        isReady = false
        files = [:]
        waitingForReady = []
        pending.values.forEach { $0(.pageEnded) }
    }

    private func call(_ name: String, _ values: Any...) async throws {
        try await send(name, values) { _ in () }
    }

    private func call<Value: Sendable>(
        _ name: String, _ values: Any..., reading: @escaping @MainActor (Any) -> Value?
    ) async throws -> Value {
        try await send(name, values, reading)
    }

    private func send<Value: Sendable>(
        _ name: String, _ values: [Any], _ reading: @escaping @MainActor (Any) -> Value?
    ) async throws -> Value {
        try await answer { answer in
            let start = { [callPage] in
                // Not if it has already failed because the page took too long to get ready.
                guard answer.continuation != nil else { return }
                callPage(name, values) { result in
                    answer.finish(result.flatMap { value in
                        reading(value).map { .success($0) } ?? .failure(Failure.unusableAnswer)
                    })
                }
            }
            // Made when `ready` arrives, and not by each caller once it runs again: that would be in any order.
            if isReady { start() } else { waitingForReady.append(start) }
        }
    }

    /// Waits for `start` to finish the answer, but neither for ever nor after the page has ended.
    private func answer<Value: Sendable>(_ start: (Answer<Value>) -> Void) async throws -> Value {
        let answer = Answer<Value>()
        let key = ObjectIdentifier(answer)
        pending[key] = { answer.finish(.failure($0)) }
        let timer = Task {
            // Not while the Mac sleeps.
            try await Task.sleep(for: timeout, clock: .suspending)
            answer.finish(.failure(Failure.noAnswer))
        }
        defer {
            timer.cancel()
            pending[key] = nil
        }
        return try await withCheckedThrowingContinuation {
            answer.continuation = $0
            start(answer)
        }
    }
}

private final class OpenFile {
    let id: String
    var file: FileID
    let mirror: TextMirror
    /// The edits that arrive while the mirror is being set to a version the page answers with. Nil at other times.
    var held: [Edit]?
    /// What the page was last told of the project.
    var words: TeXIndex?
    /// The latest telling of it.
    var sending: Task<Void, any Error>?

    init(id: String, file: FileID, mirror: TextMirror) {
        self.id = id
        self.file = file
        self.mirror = mirror
    }
}

private extension TeXIndex {
    /// As `ProjectWords` in bridge.ts, with these of its lists.
    func forPage(_ keys: Set<String>) -> [String: Any] {
        var made: [String: Any] = [:]
        if keys.contains("labels") { made["labels"] = labels }
        if keys.contains("cites") {
            made["cites"] = cites.map { ["key": $0.key, "title": $0.title, "author": $0.author, "year": $0.year] }
        }
        if keys.contains("files") { made["files"] = files }
        if keys.contains("macros") { made["macros"] = macros }
        if keys.contains("commands") { made["commands"] = commands }
        if keys.contains("environments") { made["environments"] = environments }
        return made
    }
}

private struct Edit {
    let version: Int
    let length: Int
    let edits: [TextEdit]
}

private enum Reloaded {
    case refused
    case version(Int)
}

private struct PageText {
    let text: String
    let version: Int

    init?(_ answer: Any) {
        guard let answer = answer as? [String: Any], answer.count == 2, let text = answer["text"] as? String,
              let version = wholeNumber(answer["version"])
        else { return nil }
        self.text = text
        self.version = version
    }
}

/// Takes the first result it gets and ignores the rest, such as an answer that comes after the time is up.
@MainActor private final class Answer<Value: Sendable> {
    var continuation: CheckedContinuation<Value, any Error>?

    func finish(_ result: Result<Value, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

extension EditorBridge.Failure {
    static func reading(_ error: any Error) -> any Error {
        let error = error as NSError
        guard error.domain == WKError.errorDomain else { return error }
        switch WKError.Code(rawValue: error.code) {
        case .javaScriptExceptionOccurred:
            return Self.page(error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        // The page answers with plain values only, so the last one never means what it says. It is what WebKit
        // reports for a call that was running when the page's process went away.
        case .webContentProcessTerminated, .webViewInvalidated, .javaScriptResultTypeIsUnsupported:
            return Self.pageEnded
        default:
            return error
        }
    }
}

/// A separate object because the content controller keeps its handler alive, which would leak the bridge.
private final class Relay: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var bridge: EditorBridge?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard EditorBridge.accepts(
            isMainFrame: message.frameInfo.isMainFrame, scheme: origin.protocol, host: origin.host) else { return }
        bridge?.receive(message.body)
    }

    /// Without this, WebKit may hand an address it can't load to another app on the Mac.
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        let allowed = action.targetFrame?.isMainFrame == true && EditorWebView.mayOpen(action.request.url)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        bridge?.pageEnded()
    }
}
