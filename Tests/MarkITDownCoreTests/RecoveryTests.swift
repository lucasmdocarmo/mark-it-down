import Foundation
import Testing
@testable import MarkITDownCore

private func record(_ path: String, _ text: String, at seconds: TimeInterval = 0) throws -> RecoveryRecord {
    try RecoveryRecord(url: URL(filePath: path), buffer: TextBuffer(data: Data(text.utf8)), stamp: nil,
                       date: Date(timeIntervalSince1970: seconds))
}

private func permissions(_ url: URL) -> mode_t {
    var info = stat()
    lstat(url.path, &info)
    return info.st_mode & 0o777
}

@Test func recoveryIsWrittenAfterAPauseOrFiveSecondsOfTyping() {
    let first = Date(timeIntervalSince1970: 1_000)
    func next(lastTyped: TimeInterval) -> TimeInterval {
        RecoveryTiming.nextWrite(firstUnsaved: first, lastTyped: first + lastTyped).timeIntervalSince(first)
    }
    #expect(next(lastTyped: 0) == 2)
    #expect(next(lastTyped: 1) == 3)
    #expect(next(lastTyped: 3) == 5)
    #expect(next(lastTyped: 4.5) == 5)
    #expect(next(lastTyped: 60) == 5)
}

@Test func recordsComeBackAsTheyWere() async throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("notes é.md", "a")
    let stamp = try DocumentFile.load(file).1
    // Accents written both ways, controls and a mark in the middle must all come back unit for unit.
    let text = "e\u{301} \u{E9}\r\nb\nc\r\u{0}\u{FEFF}\u{2028}😀\\\"/"
    let directory = folder.url.appending(path: "Recovery")
    var buffer = try TextBuffer(data: Data(text.utf8))
    buffer.encoding = shiftJIS
    try await RecoveryStore(directory: directory).stash(
        RecoveryRecord(url: file, buffer: buffer, stamp: stamp, date: Date()))

    // A new store, as after a crash.
    let found = try #require(await RecoveryStore(directory: directory).pending().first)
    #expect(found.url.path == file.path)
    #expect(Array(found.text.utf16) == Array(text.utf16))
    #expect(found.encoding == shiftJIS)
    #expect(found.stamp == stamp)
}

@Test func aRecoveredBufferSavesTheBytesTheLostOneWouldHave() async throws {
    let folder = try TemporaryFolder()
    let store = RecoveryStore(directory: folder.url.appending(path: "Recovery"))
    let file = try folder.file("a.md", "a\r\nb\nc\rd\r\n"), direct = try folder.file("direct.md")
    var (buffer, stamp, _) = try DocumentFile.load(file)
    try buffer.apply([TextEdit(from: 2, to: 3, insert: "e\u{301}\nz")])
    try await store.stash(RecoveryRecord(url: file, buffer: buffer, stamp: stamp, date: Date()))
    _ = try DocumentFile.save(buffer, to: direct, replacing: nil)

    let found = try #require(await store.pending().first)
    let recovered = TextBuffer(recovering: found)
    _ = try DocumentFile.save(recovered, to: found.url, replacing: found.stamp)
    #expect(try Data(contentsOf: file) == Data(contentsOf: direct))
    #expect(try Data(contentsOf: file) == Data("a\r\ne\u{301}\r\nz\nc\rd\r\n".utf8))
}

/// The buffer after its session was lost: written to disk, read back and made anew.
private func recovered(_ buffer: TextBuffer, in folder: TemporaryFolder) async throws -> TextBuffer {
    let store = RecoveryStore(directory: folder.url.appending(path: "Recovery"))
    try await store.stash(RecoveryRecord(url: folder.url.appending(path: "a.md"), buffer: buffer, stamp: nil, date: Date()))
    let found = try #require(await store.pending().first)
    return TextBuffer(recovering: found)
}

private struct Sample: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var file: Data
    var chosen: FileEncoding?
    var typed = "é\n"
    /// Set after loading, as when the owner agrees to save as UTF-8.
    var changedTo: FileEncoding?
}

private let shiftJIS = FileEncoding.system(String.Encoding.shiftJIS.rawValue)
private let mixed = "a\r\nb\nc\rd"

@Test(arguments: [
    Sample(testDescription: "UTF-8", file: Data(mixed.utf8)),
    Sample(testDescription: "UTF-8 with mark", file: [0xEF, 0xBB, 0xBF] + Data(mixed.utf8)),
    Sample(testDescription: "UTF-8 chosen, mark kept as text", file: [0xEF, 0xBB, 0xBF] + Data(mixed.utf8), chosen: .utf8),
    Sample(testDescription: "UTF-16 LE", file: [0xFF, 0xFE] + mixed.data(using: .utf16LittleEndian)!),
    Sample(testDescription: "UTF-16 BE", file: [0xFE, 0xFF] + mixed.data(using: .utf16BigEndian)!),
    Sample(testDescription: "UTF-16 LE, no mark", file: mixed.data(using: .utf16LittleEndian)!, chosen: .utf16LE),
    Sample(testDescription: "UTF-16 BE, no mark", file: mixed.data(using: .utf16BigEndian)!, chosen: .utf16BE),
    Sample(testDescription: "UTF-16 LE, no mark, then BE", file: mixed.data(using: .utf16LittleEndian)!, chosen: .utf16LE,
           changedTo: .utf16BE),
    Sample(testDescription: "Windows-1252 detected", file: Data([0xE9, 0x0D, 0x0A, 0x80])),
    Sample(testDescription: "Windows-1252 detected, looks like UTF-8", file: Data([0xE9]), typed: "Ã©"),
    Sample(testDescription: "Windows-1252 chosen, looks like UTF-8", file: Data([0xC3, 0xA9]), chosen: .windows1252, typed: "Ã"),
    Sample(testDescription: "Windows-1252, does not fit", file: Data([0xE9]), typed: "😀"),
    Sample(testDescription: "Windows-1252, then UTF-8", file: Data([0xE9]), typed: "😀", changedTo: .utf8),
    Sample(testDescription: "Shift-JIS", file: Data([0x93, 0xFA, 0x0D, 0x0A]), chosen: shiftJIS, typed: "本\n"),
    Sample(testDescription: "Shift-JIS, does not fit", file: Data([0x93, 0xFA]), chosen: shiftJIS, typed: "é"),
])
private func recoverySavesWhatADirectSaveWould(sample: Sample) async throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md")
    try sample.file.write(to: file)
    var buffer = try DocumentFile.load(file, as: sample.chosen).0
    try #require(buffer.isReversible)
    // Replaces the first character, which for Windows-1252 is the one that gives the encoding away.
    try buffer.apply([TextEdit(from: 0, to: 1, insert: sample.typed)])
    if let encoding = sample.changedTo { buffer.encoding = encoding }

    func saved(_ buffer: TextBuffer, _ name: String) throws -> Result<Data, DocumentError> {
        let file = try folder.file(name)
        do { _ = try DocumentFile.save(buffer, to: file, replacing: nil) } catch let error as DocumentError { return .failure(error) }
        return .success(try Data(contentsOf: file))
    }
    #expect(try await saved(recovered(buffer, in: folder), "recovered.md") == saved(buffer, "direct.md"))
}

@Test func aBufferThatCannotBeRebuiltIsNotStashed() async throws {
    let folder = try TemporaryFolder()
    let buffer = try TextBuffer(data: Data([0xFF, 0xFE, 0x61, 0x00, 0x62]))
    #expect(!buffer.isReversible)
    await #expect(throws: DocumentError.codec(.notReversible)) { try await recovered(buffer, in: folder) }
}

@Test func textThatDoesNotFitTheEncodingIsStillRecovered() async throws {
    let folder = try TemporaryFolder()
    let store = RecoveryStore(directory: folder.url.appending(path: "Recovery"))
    var buffer = try TextBuffer(data: Data([0xE9, 0x0D, 0x0A]))
    try buffer.apply([TextEdit(from: 1, to: 1, insert: "😀")])
    #expect(throws: CodecError.unencodable("😀")) { try buffer.encoded() }
    try await store.stash(RecoveryRecord(url: folder.file("a.md"), buffer: buffer, stamp: nil, date: Date()))
    let found = try #require(await store.pending().first)
    var recovered = TextBuffer(recovering: found)
    #expect(recovered.encoding == .windows1252)
    #expect(throws: CodecError.unencodable("😀")) { try recovered.encoded() }
    recovered.encoding = .utf8
    #expect(try recovered.encoded() == Data("é😀\r\n".utf8))
}

@Test func thereIsOneRecordPerDocumentUntilItIsCleared() async throws {
    let folder = try TemporaryFolder()
    let store = RecoveryStore(directory: folder.url.appending(path: "Recovery"))
    #expect(await store.pending().isEmpty)
    await store.clear(URL(filePath: "/x/a.md"))

    try await store.stash(record("/x/a.md", "first", at: 1))
    try await store.stash(record("/y/a.md", "other", at: 2))
    try await store.stash(record("/x/a.md", "second", at: 3))
    #expect(await store.pending().map(\.text) == ["second", "other"], "newest first")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path + "/Recovery").count == 2)

    await store.clear(URL(filePath: "/x/a.md"))
    #expect(await store.pending().map(\.text) == ["other"])
}

@Test func recordsAreReadableByTheOwnerOnly() async throws {
    let folder = try TemporaryFolder()
    let directory = folder.url.appending(path: "Recovery")
    // Made by someone else with the usual permissions.
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o755])
    let store = RecoveryStore(directory: directory)
    for text in ["a", "b"] {
        try await store.stash(record("/x/private name.md", text))
        #expect(permissions(directory) == 0o700)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.count == 1)
        #expect(!names[0].contains("private"))
        #expect(permissions(directory.appending(path: names[0])) == 0o600)
    }
}

@Test func recordsTakeNoAccessRulesFromTheirFolder() async throws {
    let folder = try TemporaryFolder()
    let directory = folder.url.appending(path: "Recovery")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    _ = try run("/bin/chmod", "+a", "everyone allow read,file_inherit", directory.path)
    try await RecoveryStore(directory: directory).stash(record("/x/a.md", "a"))
    let name = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path).first)
    #expect(try accessList(directory.appending(path: name)) == [])
}

@Test func aDamagedRecordIsSkippedAndKept() async throws {
    let folder = try TemporaryFolder()
    let directory = folder.url.appending(path: "Recovery")
    let store = RecoveryStore(directory: directory)
    try await store.stash(record("/x/a.md", "damaged"))
    let name = try #require(try FileManager.default.contentsOfDirectory(atPath: directory.path).first)
    let damaged = directory.appending(path: name)
    let half = try Data(contentsOf: damaged).prefix(20)
    try half.write(to: damaged)
    try await store.stash(record("/x/b.md", "good"))
    #expect(await store.pending().map(\.text) == ["good"])
    #expect(try Data(contentsOf: damaged) == half)
}

@Test func aFailedStashSaysSo() async throws {
    let folder = try TemporaryFolder()
    let store = RecoveryStore(directory: try folder.file("not a folder", ""))
    await #expect(throws: (any Error).self) { try await store.stash(record("/x/a.md", "a")) }
}

/// Whatever the app does first.
@Test(arguments: ["look", "stash", "clear"]) func whatAnEarlierRunLeftIsOutOfReachOfThisOne(first: String) async throws {
    let temporary = try TemporaryFolder()
    let folder = temporary.url.appending(path: "recovery")
    let url = URL(filePath: "/tmp/mid-recovery-test/a.md")
    try await RecoveryStore(directory: folder).stash(record(url.path, "one", at: 1))
    try Data("damaged".utf8).write(to: folder.appending(path: String(repeating: "0", count: 64) + ".json"))

    let second = RecoveryStore(directory: folder)
    if first == "look" { #expect(await second.leftBehind().map(\.text) == ["one"]) }
    if first == "clear" { await second.clear(url) }
    try await second.stash(record(url.path, "two", at: 2))
    await second.clear(url)
    try await second.stash(record(url.path, "three", at: 3))
    #expect(await second.pending().map(\.text) == ["three", "one"])
    #expect(await second.leftBehind().map(\.text) == ["one"])

    let third = RecoveryStore(directory: folder)
    let found = await third.leftBehind()
    #expect(found.map(\.text) == ["three", "one"])
    await third.remove(try #require(found.last))
    #expect(await third.pending().map(\.text) == ["three"])
    // The damaged one is still there, too.
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
}

/// 0: the folder can't be listed. 0o500: it can, but nothing in it can be renamed.
@Test(arguments: [0, 0o500]) func whatCouldNotBeSetAsideIsNeverReplaced(permissions: Int) async throws {
    let temporary = try TemporaryFolder()
    let folder = temporary.url.appending(path: "recovery")
    let url = URL(filePath: "/tmp/mid-recovery-test/a.md")
    try await RecoveryStore(directory: folder).stash(record(url.path, "one", at: 1))
    func allow(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder.path)
    }

    let second = RecoveryStore(directory: folder)
    try allow(permissions)
    let offered = await second.leftBehind()
    #expect(offered.map(\.text) == (permissions == 0 ? [] : ["one"]))
    await #expect(throws: (any Error).self) { try await second.stash(record(url.path, "two", at: 2)) }
    await second.clear(url)

    try allow(0o700)
    try await second.stash(record(url.path, "three", at: 3))
    // Under the name it was offered with there is this run's record now.
    for record in offered { await second.remove(record) }
    #expect(await second.pending().map(\.text) == ["three", "one"])
    await second.clear(url)
    #expect(await second.pending().map(\.text) == ["one"])
}
