import Foundation
import Testing
import WebKit
@testable import MarkITDown
import MarkITDownCore

/// `Disk/Open` is the open folder, with a document in `Open/docs`. `Disk/Out` is outside of it.
private struct Disk {
    let temporary = try! TemporaryFolder()
    let open: URL, docs: URL, out: URL, document: URL

    init() throws {
        open = try temporary.folder("Disk/Open")
        docs = try temporary.folder("Disk/Open/docs")
        out = try temporary.folder("Disk/Out")
        document = try temporary.file("Disk/Open/docs/a.md")
    }

    func resolve(_ written: String, folder: URL?, access: FileAccess = FileAccess()) -> FileAccess.Decision {
        access.resolve(request(written), folder: folder, document: document)
    }

    func resolve(_ written: String) -> FileAccess.Decision { resolve(written, folder: open) }
}

/// Built the way the page builds it.
private func request(_ written: String, document: String = "d1") -> URL {
    let unreserved = CharacterSet(charactersIn: "-_.!~*'()").union(.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7F}")))
    return URL(string: "mid-file://\(document)/" + written.addingPercentEncoding(withAllowedCharacters: unreserved)!)!
}

private func real(_ file: URL) -> URL { FileID(file).url }

// MARK: - What may be shown

@Test func filesInTheFolderAndBesideTheDocumentAreAllowed() throws {
    let disk = try Disk()
    let beside = try disk.temporary.file("Disk/Open/docs/a.png"), above = try disk.temporary.file("Disk/Open/b.png")
    #expect(disk.resolve("a.png") == .allow(real(beside)))
    #expect(disk.resolve("./a.png") == .allow(real(beside)))
    #expect(disk.resolve("../b.png") == .allow(real(above)))
    #expect(disk.resolve(above.path) == .allow(real(above)))
    // With another folder open, or none, only the document's own counts.
    for folder in [disk.out, nil] {
        #expect(disk.resolve("a.png", folder: folder) == .allow(real(beside)))
        #expect(disk.resolve("../b.png", folder: folder) == .ask(real(above)))
    }
}

/// An unsaved document has no folder of its own, and an empty path would stand for the app's current folder, often "/".
@Test(arguments: ["untitled:1", "about:blank", "file:", ""])
func aPlaceThatIsNoFileAllowsNothing(address: String) throws {
    let disk = try Disk()
    let picture = try disk.temporary.file("Disk/Open/docs/a.png")
    let nowhere = URL(string: address) ?? URL(filePath: "")
    // The current folder of the tests is the project's.
    let here = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Package.swift")
    let access = FileAccess()
    for folder in [nil, nowhere] {
        #expect(access.resolve(request(picture.path), folder: folder, document: nowhere) == .ask(real(picture)))
        #expect(access.resolve(request(here.path), folder: folder, document: nowhere) == .ask(real(here)))
        #expect(access.resolve(request("Package.swift"), folder: folder, document: nowhere) == .missing)
    }
    #expect(access.resolve(request(picture.path), folder: disk.open, document: nowhere) == .allow(real(picture)))
}

@Test func anythingElseAsksOrIsMissing() throws {
    let disk = try Disk()
    let outside = try disk.temporary.file("Disk/Out/x.png")
    // Starts with the same letters as the open folder.
    _ = try disk.temporary.folder("Disk/Open2")
    let similar = try disk.temporary.file("Disk/Open2/x.png")
    #expect(disk.resolve("../../Out/x.png") == .ask(real(outside)))
    #expect(disk.resolve("..%2F..%2FOut/x.png") == .ask(real(outside)))
    #expect(disk.resolve(outside.path) == .ask(real(outside)))
    #expect(disk.resolve("../../Open2/x.png") == .ask(real(similar)))
    #expect(disk.resolve("none.png") == .missing)
    #expect(disk.resolve("../../Out/none.png") == .missing)
}

@Test func linksCountForWhereTheyLead() throws {
    let disk = try Disk()
    let outside = try disk.temporary.file("Disk/Out/x.png"), inside = try disk.temporary.file("Disk/Open/b.png")
    _ = try disk.temporary.link("Disk/Open/docs/file.png", to: outside)
    _ = try disk.temporary.link("Disk/Open/docs/folder", to: disk.out)
    _ = try disk.temporary.link("Disk/Out/back.png", to: inside)
    #expect(disk.resolve("file.png") == .ask(real(outside)))
    #expect(disk.resolve("folder/x.png") == .ask(real(outside)))
    #expect(disk.resolve("../../Out/back.png") == .allow(real(inside)))
    // The open folder may itself be reached through a link.
    let link = try disk.temporary.link("Disk/link", to: disk.open)
    #expect(disk.resolve("../b.png", folder: link) == .allow(real(inside)))
}

/// Opening a file that nobody may read fails, so what is only asked about has not been opened.
@Test func nothingOutsideIsOpenedBeforeItIsAllowed() throws {
    let disk = try Disk()
    let outside = try disk.temporary.file("Disk/Out/x.png")
    _ = try disk.temporary.link("Disk/Open/docs/link.png", to: outside)
    #expect(chmod(outside.path, 0) == 0)
    #expect(disk.resolve("../../Out/x.png") == .ask(real(outside)))
    #expect(disk.resolve("link.png") == .ask(real(outside)))
    // Once allowed it is, and that it can't be read is not the same as missing.
    var access = FileAccess()
    access.allow(real(outside))
    #expect(disk.resolve("link.png", folder: disk.open, access: access) == .failed)
    for code in [EMFILE, ENFILE, EACCES, EIO] { #expect(!FileFailure(code: code).isMissing) }
}

@Test func theCheckedFileIsTheOneThatIsRead() throws {
    let disk = try Disk()
    let picture = try disk.temporary.file("Disk/Open/docs/a.png", "good")
    let secret = try disk.temporary.file("Disk/Out/x.png", "secret")
    guard case .allowed(let file) = FileAccess().open(request("a.png"), folder: disk.open, document: disk.document)
    else { return #expect(Bool(false), "not allowed") }
    try FileManager.default.removeItem(at: picture)
    _ = try disk.temporary.link("Disk/Open/docs/a.png", to: secret)
    #expect(file.read(0..<file.size) == Data("good".utf8))
}

@Test func onlyRegularFilesAreOpened() throws {
    let disk = try Disk()
    #expect(mkfifo(disk.docs.appending(path: "pipe.png").path, 0o600) == 0)
    _ = try disk.temporary.folder("Disk/Open/docs/folder.png")
    #expect(disk.resolve("pipe.png") == .missing)
    #expect(disk.resolve("folder.png") == .missing)
    #expect(disk.resolve("/dev/null") == .missing)
    #expect(disk.resolve("..") == .missing)
}

@Test(arguments: [
    ("my pic.png", "my pic.png"), ("my pic.png", "my%20pic.png"), ("a%20b.png", "a%20b.png"),
    ("caf\u{E9}.png", "cafe\u{301}.png"), ("cafe\u{301}.png", "caf%C3%A9.png"),
    ("a#b.png", "a#b.png"), ("a#b.png", "a%23b.png"), ("what?.png", "what?.png"), ("what?.png", "what%3F.png"),
    ("a.svg", "a.svg#part"), ("a.png", "a.png?raw=true"),
    ("100%.png", "100%.png"), ("50% off.png", "50%%20off.png"), ("%FF.png", "%FF.png"), ("%zz.png", "%zz.png"),
])
func aNameIsFoundHoweverItIsWritten(name: String, written: String) throws {
    let disk = try Disk()
    let file = try disk.temporary.file("Disk/Open/docs/" + name)
    #expect(disk.resolve(written) == .allow(real(file)))
}

@Test func anAddressWrittenWithoutEncodingWorksToo() throws {
    let disk = try Disk()
    let file = try disk.temporary.file("Disk/Open/docs/a#b c.png")
    let address = try #require(URL(string: "mid-file://d1/a#b%20c.png"))
    #expect(FileAccess().resolve(address, folder: nil, document: disk.document) == .allow(real(file)))
    for bad in ["mid-file://d1", "mid-file://d1/", "mid-file:///a.png", "mid-app://d1/a.png", "mid-file://d1/%00"] {
        #expect(FileAccess().resolve(URL(string: bad)!, folder: nil, document: disk.document) == .missing)
    }
}

// MARK: - Ranges

@Test(arguments: [
    (nil, .whole), ("bytes=0-1", .part(0..<2)), ("bytes=5-", .part(5..<10)), ("bytes=-5", .part(5..<10)),
    ("bytes=8-99999999999999999999", .part(8..<10)), ("bytes=-50", .part(0..<10)),
    ("bytes=10-", .unsatisfiable), ("bytes=99999999999999999999-", .unsatisfiable), ("bytes=-0", .unsatisfiable),
    ("bytes=5-2", .whole), ("bytes=-", .whole), ("bytes=a-b", .whole), ("bytes=0-1,4-5", .whole), ("lines=0-1", .whole),
] as [(String?, ByteRange)])
func aRangeHeaderNamesAPartOfTenBytes(header: String?, expected: ByteRange) {
    #expect(ByteRange(header, size: 10) == expected)
}

@Test func anEmptyFileHasNoParts() {
    #expect(ByteRange("bytes=0-", size: 0) == .unsatisfiable)
    #expect(ByteRange("bytes=-5", size: 0) == .unsatisfiable)
    #expect(ByteRange(nil, size: 0) == .whole)
}

// MARK: - The handler

/// Stands in for WebKit's task, which throws an exception when it is used after it was stopped or done, or out of order.
@MainActor private final class FakeTask: NSObject, @preconcurrency WKURLSchemeTask {
    let request: URLRequest
    var response: HTTPURLResponse?
    var pieces: [Data] = []
    var isDone = false, hasFailed = false, isStopped = false
    var misuse: [String] = []
    var onPiece: () -> Void = {}

    init(_ url: URL, method: String = "GET", range: String? = nil, accept: String? = nil) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        self.request = request
    }

    var body: Data { pieces.reduce(Data(), +) }
    func header(_ name: String) -> String? { response?.value(forHTTPHeaderField: name) }

    private func use(_ name: String, needsResponse: Bool = true) {
        if isStopped || isDone || needsResponse != (response != nil) { misuse.append(name) }
    }
    func didReceive(_ response: URLResponse) {
        use("response", needsResponse: false)
        self.response = response as? HTTPURLResponse
    }
    func didReceive(_ data: Data) {
        use("data")
        pieces.append(data)
        onPiece()
    }
    func didFinish() {
        use("finish")
        isDone = true
    }
    func didFailWithError(_ error: any Error) {
        use("fail")
        (isDone, hasFailed) = (true, true)
    }
}

@MainActor private struct Server {
    let disk: Disk
    let handler: FileSchemeHandler

    init() throws {
        let disk = try Disk()
        self.disk = disk
        handler = FileSchemeHandler { $0 == "d1" ? (disk.document, disk.open) : nil }
    }

    func start(_ task: FakeTask) { handler.start(task) }

    func stop(_ task: FakeTask) {
        task.isStopped = true
        handler.stop(task)
    }

    func get(_ url: URL, method: String = "GET", range: String? = nil, accept: String? = nil) async throws -> FakeTask {
        let task = FakeTask(url, method: method, range: range, accept: accept)
        start(task)
        try await until { task.isDone }
        #expect(task.misuse == [])
        return task
    }
}

@Test @MainActor func aWholeFileAPartAndOnlyTheHeaders() async throws {
    let server = try Server()
    _ = try server.disk.temporary.file("Disk/Open/docs/clip.mp4", "0123456789")
    let url = request("clip.mp4")

    let whole = try await server.get(url)
    #expect(whole.response?.statusCode == 200)
    #expect(whole.body == Data("0123456789".utf8))
    #expect(whole.header("Accept-Ranges") == "bytes")
    #expect(whole.header("Content-Length") == "10")
    #expect(whole.header("Content-Type") == "video/mp4")
    #expect(whole.header("X-Content-Type-Options") == "nosniff")

    let part = try await server.get(url, range: "bytes=0-1")
    #expect(part.response?.statusCode == 206)
    #expect(part.body == Data("01".utf8))
    #expect(part.header("Content-Range") == "bytes 0-1/10")
    #expect(part.header("Content-Length") == "2")

    let past = try await server.get(url, range: "bytes=10-")
    #expect(past.response?.statusCode == 416)
    #expect(past.body.isEmpty)
    #expect(past.header("Content-Range") == "bytes */10")

    let head = try await server.get(url, method: "HEAD", range: "bytes=0-1")
    #expect(head.response?.statusCode == 200)
    #expect(head.header("Content-Length") == "10")
    #expect(head.body.isEmpty)

    #expect(try await server.get(url, method: "POST").response?.statusCode == 405)
}

@Test @MainActor func aPartIsAtMostFourMegabytes() async throws {
    let server = try Server()
    let most = 4 * 1024 * 1024, size = most + 10
    let contents = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 % 251) })
    try contents.write(to: server.disk.docs.appending(path: "a.mov"))
    for (range, expected) in [
        ("bytes=0-", 0..<most), ("bytes=0-\(size - 1)", 0..<most),
        ("bytes=0-\(most - 1)", 0..<most), ("bytes=0-\(most)", 0..<most), ("bytes=0-\(most - 2)", 0..<most - 1),
        ("bytes=10-", 10..<size), ("bytes=9-", 9..<size - 1), ("bytes=\(size - 3)-", size - 3..<size),
        ("bytes=-\(most + 5)", 5..<most + 5), ("bytes=-3", size - 3..<size),
    ] {
        let part = try await server.get(request("a.mov"), range: range)
        #expect(part.response?.statusCode == 206)
        #expect(part.header("Content-Range") == "bytes \(expected.lowerBound)-\(expected.upperBound - 1)/\(size)", "\(range)")
        #expect(part.header("Content-Length") == "\(expected.count)", "\(range)")
        #expect(part.body == contents[expected], "\(range)")
    }
    #expect(try await server.get(request("a.mov")).body == contents)
}

@Test @MainActor func onlyPicturesVideoAndSoundAreServed() async throws {
    let server = try Server()
    let types = [
        "png": "image/png", "jpg": "image/jpeg", "JPEG": "image/jpeg", "webp": "image/webp", "heic": "image/heic",
        "avif": "image/avif", "bmp": "image/bmp", "ico": "image/x-icon", "gif": "image/gif",
        "apng": "image/apng", "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "flac": "audio/flac",
    ]
    for (kind, type) in types {
        _ = try server.disk.temporary.file("Disk/Open/docs/a.\(kind)")
        #expect(try await server.get(request("a.\(kind)")).header("Content-Type") == type)
    }
    for name in ["a.html", "a.js", "a.ts", "a.pdf", "a.md", "noname"] {
        let file = try server.disk.temporary.file("Disk/Open/docs/" + name, "text")
        let answer = try await server.get(request(name))
        #expect(answer.response?.statusCode == 415, "\(name)")
        #expect(answer.body.isEmpty)
        // Nor under another name.
        _ = try server.disk.temporary.link("Disk/Open/docs/\(name).png", to: file)
        #expect(try await server.get(request(name + ".png")).response?.statusCode == 415, "\(name)")
    }
}

@Test @MainActor func aDrawingGoesOnlyToTheCodeThatChecksIt() async throws {
    let server = try Server(), kind = "image/svg+xml"
    let drawing = try server.disk.temporary.file("Disk/Open/docs/a.svg", "<svg/>")
    _ = try server.disk.temporary.link("Disk/Open/docs/b.png", to: drawing)
    for name in ["a.svg", "b.png"] {
        // What WebKit asks with for an `<img>`, and what it may ask with one day.
        for accept in [nil, "*/*", "image/webp,image/avif,image/svg+xml;q=0.8,*/*;q=0.5", "image/svg+xml, image/png"] {
            let refused = try await server.get(request(name), accept: accept)
            #expect(refused.response?.statusCode == 415 && refused.body.isEmpty, "\(name) \(accept ?? "-")")
        }
        let asked = try await server.get(request(name), method: "HEAD")
        #expect(asked.response?.statusCode == 200 && asked.header("Content-Type") == kind)
        let given = try await server.get(request(name), accept: kind)
        #expect(given.body == Data("<svg/>".utf8) && given.header("Content-Type") == kind)
        let policy = try #require(given.header("Content-Security-Policy"))
        #expect(policy.contains("default-src 'none'") && !policy.contains("script-src"))
    }
}

/// The page may read whether a file can be shown, and drawings. It never reads another file.
@Test @MainActor func onlyThePageReadsAndOnlyDrawings() async throws {
    let server = try Server(), allow = "Access-Control-Allow-Origin", kind = "image/svg+xml"
    for name in ["Open/docs/a.svg", "Open/docs/a.png", "Out/x.png", "Out/x.svg"] { _ = try server.disk.temporary.file("Disk/" + name) }
    for (path, status) in [("a.png", 200), ("a.svg", 200), ("../../Out/x.png", 403), ("none.png", 404), ("a.md", 415)] {
        let asked = try await server.get(request(path), method: "HEAD")
        #expect(asked.response?.statusCode == status && asked.header(allow) == "mid-app://app", "\(path)")
    }
    #expect(try await server.get(request("a.svg"), accept: kind).header(allow) == "mid-app://app")
    for path in ["a.png", "../../Out/x.svg", "a.md"] {
        #expect(try await server.get(request(path), accept: kind).header(allow) == nil, "\(path)")
    }
}

@Test @MainActor func aFileOutsideIsServedOnceTheOwnerAllowsIt() async throws {
    let server = try Server()
    let outside = try server.disk.temporary.file("Disk/Out/x.png", "picture")
    let other = try server.disk.temporary.file("Disk/Out/y.png", "other")
    let refused = try await server.get(request("../../Out/x.png"))
    #expect(refused.response?.statusCode == 403)
    #expect(refused.body.isEmpty)
    guard case .ask(let file) = server.disk.resolve("../../Out/x.png") else { return #expect(Bool(false), "didn't ask") }
    #expect(file == real(outside))

    // Swapped while the owner is being asked: the answer was about another file.
    try FileManager.default.removeItem(at: outside)
    _ = try server.disk.temporary.link("Disk/Out/x.png", to: other)
    server.handler.allow(file)
    #expect(try await server.get(request("../../Out/x.png")).response?.statusCode == 403)
    #expect(try await server.get(request("../../Out/y.png")).response?.statusCode == 403)

    try FileManager.default.removeItem(at: outside)
    _ = try server.disk.temporary.file("Disk/Out/x.png", "picture")
    #expect(try await server.get(request("../../Out/x.png")).body == Data("picture".utf8))
    #expect(try await server.get(request("../../Out/y.png")).response?.statusCode == 403)
    // What is allowed is that file, not whatever its name leads to later.
    try FileManager.default.removeItem(at: outside)
    _ = try server.disk.temporary.link("Disk/Out/x.png", to: other)
    #expect(try await server.get(request("../../Out/x.png")).response?.statusCode == 403)
}

@Test @MainActor func missingFilesAndUnknownDocumentsAreNotFound() async throws {
    let server = try Server()
    _ = try server.disk.temporary.file("Disk/Open/docs/a.png")
    #expect(try await server.get(request("none.png")).response?.statusCode == 404)
    #expect(try await server.get(request("a.png", document: "d2")).response?.statusCode == 404)
}

@Test @MainActor func aLargeFileComesInPiecesAndACancelEndsItAtOnce() async throws {
    let server = try Server()
    let contents = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 / 1000) })
    try contents.write(to: server.disk.docs.appending(path: "a.mov"))
    let whole = try await server.get(request("a.mov"))
    #expect(whole.body == contents)
    #expect(whole.pieces.map(\.count) == [262_144, 262_144, 262_144, 213_568])

    // From inside a call to the task, while a piece is being read, and before anything was sent.
    let inside = FakeTask(request("a.mov")), between = FakeTask(request("a.mov")), early = FakeTask(request("a.mov"))
    inside.onPiece = { [unowned inside] in server.stop(inside) }
    between.onPiece = { [unowned between] in Task { server.stop(between) } }
    server.start(inside)
    server.start(between)
    server.start(early)
    server.stop(early)
    try await until { inside.isStopped && between.isStopped }
    // Longer than the rest of the stopped ones would have taken.
    for _ in 0..<3 { _ = try await server.get(request("a.mov")) }
    for task in [inside, between, early] {
        #expect(task.misuse == [])
        #expect(!task.isDone)
    }
    #expect(inside.pieces.count == 1)
    #expect(early.response == nil)
}

@Test @MainActor func aFileThatGetsShorterWhileItIsSentFails() async throws {
    let server = try Server()
    let file = server.disk.docs.appending(path: "a.mov")
    try Data(count: 1_000_000).write(to: file)
    let task = FakeTask(request("a.mov"))
    task.onPiece = { truncate(file.path, 300_000) }
    server.start(task)
    try await until { task.isDone }
    #expect(task.hasFailed)
    #expect(task.misuse == [])
}

/// How many of its files this process has open below `folder`.
private func openFiles(below folder: URL) -> Int {
    let folder = real(folder).path + "/"
    return (0..<min(getdtablesize(), 1024)).count { descriptor in
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return fcntl(descriptor, F_GETPATH, &path) == 0 && path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.hasPrefix(folder)
    }
}

@Test @MainActor func manyRequestsTakeTurnsAndAllAreAnswered() async throws {
    let server = try Server()
    let contents = Data(count: 600_000)
    for number in 0..<100 { try contents.write(to: server.disk.docs.appending(path: "\(number).png")) }
    var mostOpen = 0, order: [Int] = []
    let tasks = (0..<100).map { number in
        let task = FakeTask(request("\(number).png"))
        task.onPiece = { [unowned task] in
            mostOpen = max(mostOpen, openFiles(below: server.disk.docs))
            if task.pieces.count == 1 { order.append(number) }
        }
        return task
    }
    tasks.forEach(server.start)
    // One of those under way, and some that wait.
    let stopped = [3, 60, 61, 99]
    for number in stopped { server.stop(tasks[number]) }
    let others = (0..<100).filter { !stopped.contains($0) }
    try await until { others.allSatisfy { tasks[$0].isDone } }
    #expect(others.allSatisfy { tasks[$0].response?.statusCode == 200 && tasks[$0].body == contents })
    #expect(stopped.allSatisfy { tasks[$0].response == nil })
    #expect(tasks.allSatisfy { $0.misuse == [] })
    #expect((2...24).contains(mostOpen), "\(mostOpen) open")
    // The first of them come before the last.
    #expect(Set(order.prefix(24)).isDisjoint(with: 72..<100))
    #expect(openFiles(below: server.disk.docs) == 0)
}
