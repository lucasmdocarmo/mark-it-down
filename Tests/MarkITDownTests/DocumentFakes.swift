import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

/// Stands in for the bridge and its page: it has a text of its own, and edits that can be held up on their way.
@MainActor final class FakePage: DocumentPage {
    final class Shown {
        let mirror: TextMirror
        var text: [UInt16]
        var version = 0
        /// Its version at the last `flush`.
        var flushed = 0
        var view: ViewState
        var onTheirWay: [(edit: TextEdit, version: Int, length: Int)] = []

        @MainActor init(_ mirror: TextMirror, _ view: ViewState) {
            self.mirror = mirror
            self.view = view
            text = Array(mirror.buffer.text.utf16)
        }
    }

    weak var documents: (any DocumentPageObserver)?
    var hasEnded = false
    var files: [FileID: Shown] = [:]
    var calls: [String] = []
    var restarts = 0
    /// Edits arrive only with the next `flush`.
    var isSlow = false
    /// Runs in the middle of a call of this name.
    var during: [String: () async throws -> Void] = [:]

    private func call(_ name: String, _ file: FileID) async throws -> Shown {
        calls.append(name)
        guard !hasEnded else { throw EditorBridge.Failure.pageEnded }
        guard let shown = files[file] else { throw EditorBridge.Failure.notOpen }
        try await during[name]?()
        guard !hasEnded else { throw EditorBridge.Failure.pageEnded }
        return shown
    }

    func open(_ file: FileID, _ mirror: TextMirror, kind: String, view: ViewState, base: String) async throws {
        guard !hasEnded else { throw EditorBridge.Failure.pageEnded }
        guard files[file] == nil else { throw EditorBridge.Failure.alreadyOpen }
        mirror.replace(with: mirror.buffer, version: 0)
        files[file] = Shown(mirror, view)
        _ = try await call("open", file)
    }

    func close(_ file: FileID) async throws {
        _ = try await call("close", file)
        files[file] = nil
    }

    func rename(_ old: FileID, to new: FileID) throws {
        guard let shown = files[old] else { throw EditorBridge.Failure.notOpen }
        guard files[new] == nil else { throw EditorBridge.Failure.alreadyOpen }
        (files[old], files[new]) = (nil, shown)
    }

    func setReadOnly(_ file: FileID, _ on: Bool) async throws { try await call("setReadOnly", file).view.readOnly = on }

    func flush(_ file: FileID) async throws -> Int {
        let shown = try await call("flush", file)
        deliver(file)
        shown.flushed = shown.version
        return shown.version
    }

    func reload(_ file: FileID, with buffer: TextBuffer, ifStill version: Int) async throws -> Bool {
        let shown = try await call("reload", file)
        guard shown.version == version else { return false }
        shown.version += 1
        shown.text = Array(buffer.text.utf16)
        shown.mirror.replace(with: buffer, version: shown.version)
        return true
    }

    func view(_ file: FileID) async throws -> ViewState { try await call("view", file).view }

    func restart() {
        restarts += 1
        hasEnded = false
        files = [:]
    }

    /// The page's process goes away.
    func crash() {
        files = [:]
        hasEnded = true
        documents?.pageEnded(self)
    }

    func replace(_ from: Int, _ to: Int, with text: String, in file: FileID) {
        guard let shown = files[file], !shown.view.readOnly else { return }
        shown.text.replaceSubrange(from..<to, with: Array(text.utf16))
        shown.version += 1
        shown.onTheirWay.append((TextEdit(from: from, to: to, insert: text), shown.version, shown.text.count))
        if !isSlow { deliver(file) }
    }

    /// Types at the beginning.
    func type(_ text: String, in file: FileID) { replace(0, 0, with: text, in: file) }

    private func deliver(_ file: FileID) {
        guard let shown = files[file] else { return }
        let edits = shown.onTheirWay
        shown.onTheirWay = []
        for (edit, version, length) in edits {
            do { try shown.mirror.apply([edit], version: version, length: length) } catch {
                Issue.record("the mirror went out of step: \(error)")
            }
            documents?.pageChanged(file)
        }
    }
}

/// Holds up whatever runs into it on another thread, until it is opened.
final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false
    private var count = 0

    func pass() {
        condition.withLock {
            count += 1
            while !isOpen { condition.wait() }
        }
    }

    var arrived: Int { condition.withLock { count } }

    func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }
}

/// What the test writer does besides saving, and what it has seen.
final class FakeDisk: @unchecked Sendable {
    /// For another program that must not come between the look at a file and its replacement, which nothing can prevent.
    let turn = NSLock()
    private let lock = NSLock()
    private var _before: @Sendable (URL) throws -> Void = { _ in }
    private var _after: @Sendable () throws -> Void = {}
    private var _writes = 0, _running = 0, _overlapped = false

    var before: @Sendable (URL) throws -> Void {
        get { lock.withLock { _before } }
        set { lock.withLock { _before = newValue } }
    }
    var after: @Sendable () throws -> Void {
        get { lock.withLock { _after } }
        set { lock.withLock { _after = newValue } }
    }
    var writes: Int { lock.withLock { _writes } }
    var overlapped: Bool { lock.withLock { _overlapped } }

    func write(_ buffer: TextBuffer, _ url: URL, _ stamp: FileStamp?) throws -> FileStamp {
        lock.withLock {
            _writes += 1
            _running += 1
            if _running > 1 { _overlapped = true }
        }
        defer { lock.withLock { _running -= 1 } }
        try before(url)
        let written = try turn.withLock { try DocumentFile.save(buffer, to: url, replacing: stamp) }
        try after()
        return written
    }
}

/// A controller with a fake page and clock, and real files in a folder of its own.
@MainActor final class Desk {
    let folder: URL
    let page = FakePage()
    let disk = FakeDisk()
    /// To look into the folder with, and to leave something behind there before `makeController`.
    let recovery: RecoveryStore
    /// Made when it is first used: two at once would take each other's copies for those of an earlier run.
    private(set) lazy var documents = makeController()
    var time = Date(timeIntervalSinceReferenceDate: 0)
    private var run = 0
    var changes: [FileID] = []
    var errors: [DocumentFailure] = []

    init() throws {
        folder = URL.temporaryDirectory.appending(path: "mid-task8-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        recovery = RecoveryStore(directory: folder.appending(path: "recovery"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// What is waiting for the time to pass never gets to the end of it.
    func endRun() { run += 1 }

    /// A second one is what the next run of the app would have. The run before it is over.
    func makeController() -> DocumentController {
        endRun()
        let run = run
        let controller = DocumentController(
            recovery: RecoveryStore(directory: folder.appending(path: "recovery")),
            clock: DocumentClock(now: { [weak self] in self?.time ?? .distantPast }, sleep: { [weak self] seconds in
                guard let end = self.map({ $0.time + seconds }) else { throw CancellationError() }
                while let time = self?.time, time < end { try await Task.sleep(for: .milliseconds(1)) }
                if self?.run != run { throw CancellationError() }
            }),
            writeFile: { [disk] in try disk.write($0, $1, $2) })
        controller.onChange = { [weak self] in self?.changes.append($0) }
        controller.onError = { [weak self] in self?.errors.append($1) }
        return controller
    }

    func file(_ name: String, _ text: String) throws -> FileID { try file(name, Data(text.utf8)) }

    func file(_ name: String, _ data: Data) throws -> FileID {
        let url = folder.appending(path: name)
        try data.write(to: url)
        return FileID(url)
    }

    func opened(_ name: String = "a.md", _ text: String = "saved") async throws -> FileID {
        let file = try file(name, text)
        await documents.open(file, in: page)
        #expect(documents.status(file) == .clean)
        return file
    }

    /// Another program writes the file.
    func overwrite(_ file: FileID, _ text: String) throws { try Data(text.utf8).write(to: file.url) }

    func onDisk(_ file: FileID) -> String? { (try? Data(contentsOf: file.url)).map { String(decoding: $0, as: UTF8.self) } }

    /// What the page shows.
    func shown(_ file: FileID) -> String? { page.files[file].map { String(decoding: $0.text, as: UTF16.self) } }

    func copies() async -> [String] { await recovery.pending().map(\.text) }

    func until(_ location: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while try await !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(3)) }
        #expect(try await condition(), sourceLocation: location)
    }

    /// Time enough for something that must not happen.
    func pause() async throws { try await Task.sleep(for: .milliseconds(40)) }
}
