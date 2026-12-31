import Foundation
import Testing
@testable import MarkITDownCore

/// A folder for one test, removed with everything in it even when a test took its permissions away.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "MarkITDownTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit {
        chmod(url.path, 0o700)
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String, _ contents: String? = nil) throws -> URL {
        let file = url.appending(path: name)
        if let contents { try Data(contents.utf8).write(to: file) }
        return file
    }

    var names: [String] { get throws { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() } }
}

private func info(_ url: URL) -> stat {
    var info = stat()
    lstat(url.path, &info)
    return info
}

private func bytes(_ string: String) -> Data { Data(string.utf8) }

/// The file as loaded, with "X" typed at its start.
private func loadAndEdit(_ url: URL) throws -> (buffer: TextBuffer, stamp: FileStamp) {
    var (buffer, stamp, _) = try DocumentFile.load(url)
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "X")])
    return (buffer, stamp)
}

private func newBuffer(_ string: String) throws -> TextBuffer { try TextBuffer(data: bytes(string)) }

private struct SetAttribute: Error {}

private func setAttribute(_ value: String, on url: URL) throws {
    guard setxattr(url.path, "com.example.tag", value, value.utf8.count, 0, 0) == 0 else { throw SetAttribute() }
}

private func attribute(of url: URL) -> String? {
    var value = [UInt8](repeating: 0, count: 100)
    let length = getxattr(url.path, "com.example.tag", &value, value.count, 0, 0)
    return length < 0 ? nil : String(decoding: value[..<length], as: UTF8.self)
}

// MARK: - Loading

@Test func loadGivesTheTextAStampAndWhetherItCanBeWritten() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a\r\nb")
    let (buffer, stamp, isWritable) = try DocumentFile.load(file)
    #expect(try buffer.encoded() == bytes("a\r\nb"))
    #expect(isWritable)
    #expect(stamp.size == 4)
    #expect(stamp.inode == info(file).st_ino)
    #expect(stamp.sha256.map { String(format: "%02x", $0) }.joined()
        == "18745f36a05e29072709042d6062ce54f1b08ff36c27ba80c39f81fb010c8ce2")

    chmod(file.path, 0o444)
    #expect(try DocumentFile.load(file).isWritable == false)
}

@Test func loadCanBeToldTheEncoding() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "é")
    #expect(try DocumentFile.load(file, as: .windows1252).0.text == "Ã©")
    // 0x81 0xFF is no Shift-JIS character.
    try Data([0x81, 0xFF]).write(to: file)
    let shiftJIS = FileEncoding.system(String.Encoding.shiftJIS.rawValue)
    #expect(throws: DocumentError.codec(.undecodable)) { try DocumentFile.load(file, as: shiftJIS) }
}

// Opening the pipe the wrong way would hang this test.
@Test func loadRefusesWhatIsNotAFile() throws {
    let folder = try TemporaryFolder()
    let pipe = folder.url.appending(path: "pipe")
    #expect(mkfifo(pipe.path, 0o600) == 0)
    for url in [folder.url, pipe] {
        #expect { try DocumentFile.load(url) } throws: {
            if case DocumentError.unreadable = $0 { true } else { false }
        }
    }
    #expect(throws: DocumentError.deleted) { try DocumentFile.load(folder.url.appending(path: "none")) }
}

@Test func loadRefusesMoreThan100MB() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("big.md", "")
    // Takes no space on disk.
    #expect(truncate(file.path, 100_000_001) == 0)
    #expect(throws: DocumentError.tooLarge(100_000_001)) { try DocumentFile.load(file) }
    #expect(DocumentFile.maximumSize == 100_000_000)

    let small = try folder.file("small.md", "12345")
    #expect(try DocumentFile.read(small.path, limit: 5).contents == bytes("12345"))
    #expect(throws: DocumentError.tooLarge(5)) { try DocumentFile.read(small.path, limit: 4) }

    // A file that grew after its size was looked up is still not read past the limit.
    let open = try FileHandle(forReadingFrom: small)
    #expect(throws: DocumentError.tooLarge(4)) { try DocumentFile.readAll(open.fileDescriptor, limit: 3) }
    try open.seek(toOffset: 0)
    #expect(try DocumentFile.readAll(open.fileDescriptor, limit: 5) == bytes("12345"))
}

// MARK: - Saving

@Test func saveWritesTheTextAndReturnsAStampForTheNextSave() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a\r\nb\nc")
    var (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino
    stamp = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: file) == bytes("Xa\r\nb\nc"))
    #expect(info(file).st_ino != inode, "replaced as a whole, not written in place")
    #expect(try DocumentFile.load(file).1 == stamp)

    try buffer.apply([TextEdit(from: 0, to: 1, insert: "")])
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: file) == bytes("a\r\nb\nc"))
    #expect(try folder.names == ["a.md"])
}

@Test func saveThroughLinksChangesTheTargetAndKeepsTheLinks() throws {
    let folder = try TemporaryFolder()
    let inner = folder.url.appending(path: "inner")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
    let target = try folder.file("inner/target.md", "a")
    let first = folder.url.appending(path: "first.md"), second = folder.url.appending(path: "second.md")
    symlink("inner/target.md", first.path)
    symlink(first.path, second.path)

    let (buffer, stamp) = try loadAndEdit(second)
    _ = try DocumentFile.save(buffer, to: second, replacing: stamp)
    #expect(try Data(contentsOf: target) == bytes("Xa"))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: first.path) == "inner/target.md")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: second.path) == first.path)

    // The link outlives its target too.
    try FileManager.default.removeItem(at: target)
    #expect(throws: DocumentError.deleted) { try DocumentFile.save(buffer, to: second, replacing: stamp) }
    _ = try DocumentFile.save(buffer, to: second, replacing: stamp, force: true)
    #expect(try Data(contentsOf: target) == bytes("Xa"))
    #expect(info(second).st_mode & S_IFMT == S_IFLNK)
}

@Test func linksInACircleAreAnError() throws {
    let folder = try TemporaryFolder()
    let link = folder.url.appending(path: "a")
    symlink("a", link.path)
    #expect { try DocumentFile.save(newBuffer("a"), to: link, replacing: nil, force: true) } throws: {
        if case DocumentError.writeFailed = $0 { true } else { false }
    }
}

@Test func saveKeepsMetadataButNotTheOldModifiedTime() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    chmod(file.path, 0o640)
    // A group other than the folder's, which a new file would not get by itself.
    #expect(chown(file.path, getuid(), 12) == 0)
    try setAttribute("kept", on: file)
    let created = Date(timeIntervalSince1970: 1_000_000_000), modified = Date(timeIntervalSince1970: 1_100_000_000)
    try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: file.path)

    let (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino, before = time(nil)
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp)
    let after = info(file)
    #expect(after.st_ino != inode)
    #expect(after.st_mode & 0o7777 == 0o640)
    #expect(after.st_gid == 12)
    #expect(attribute(of: file) == "kept")
    #expect(after.st_birthtimespec.tv_sec == 1_000_000_000)
    #expect(after.st_mtimespec.tv_sec >= before)
}

func run(_ tool: String, _ arguments: String...) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(filePath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    try process.run()
    let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: output, as: UTF8.self)
}

@Test func accessControlListsSurvive() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, first) = try loadAndEdit(file)
    var stamp = first
    // The second one forbids replacing the file, so it is written in place.
    for (rule, replaced) in [("everyone allow read", true), ("everyone deny delete", false)] {
        _ = try run("/bin/chmod", "+a", rule, file.path)
        let inode = info(file).st_ino
        stamp = try DocumentFile.save(buffer, to: file, replacing: stamp)
        #expect(try Data(contentsOf: file) == bytes("Xa"))
        #expect((info(file).st_ino != inode) == replaced)
        #expect(try run("/bin/ls", "-le", file.path).contains(rule))
        #expect(try folder.names == ["a.md"])
        _ = try run("/bin/chmod", "-N", file.path)
    }
    _ = try run("/bin/chmod", "+a", "everyone deny write", file.path)
    #expect(throws: DocumentError.notWritable) {
        try DocumentFile.save(buffer, to: file, replacing: nil, force: true)
    }
    _ = try run("/bin/chmod", "-N", file.path)
}

/// Whether the file is marked to take no rules from its folder, which `ls` does not show.
private func refusesInheritance(_ url: URL) -> Bool {
    guard let list = acl_get_file(url.path, ACL_TYPE_EXTENDED) else { return false }
    defer { acl_free(UnsafeMutableRawPointer(list)) }
    var flags: acl_flagset_t?
    return acl_get_flagset_np(UnsafeMutableRawPointer(list), &flags) != 0 || acl_get_flag_np(flags, ACL_FLAG_NO_INHERIT) != 0
}

func accessList(_ url: URL) throws -> [Substring] {
    try run("/bin/ls", "-lde", url.path).split(separator: "\n").dropFirst().map { $0 }
}

// Rules a folder hands down to new files would open a private file to others.
@Test func savingAddsNoneOfTheFoldersAccessRules() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    chmod(file.path, 0o600)
    _ = try run("/bin/chmod", "+a", "everyone allow read,file_inherit", folder.url.path)
    let (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino
    var whileWriting: [Substring]?
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, write: {
        let temporary = try #require(try folder.names.first { $0.hasSuffix(".tmp") })
        whileWriting = try accessList(folder.url.appending(path: temporary))
        try DocumentFile.writeAll($0, $1)
    })
    #expect(whileWriting == [])
    #expect(try accessList(file) == [])
    #expect(info(file).st_ino != inode)

    // A new file has no original to follow, so the folder's rules apply.
    let new = try folder.file("new.md")
    _ = try DocumentFile.save(buffer, to: new, replacing: nil)
    #expect(try accessList(new).first?.contains("inherited allow read") == true)
    #expect(!refusesInheritance(file) && !refusesInheritance(new))
}

// Clearing the rules after creating the file leaves a moment in which others can open it and keep reading.
@Test func aPrivateFileIsClosedFromTheMomentItExists() throws {
    let folder = try TemporaryFolder()
    _ = try run("/bin/chmod", "+a", "everyone allow read,file_inherit", folder.url.path)
    let file = try folder.file("private")
    let open = try DocumentFile.createPrivate(file.path)
    defer { close(open) }
    #expect(try accessList(file) == [])
    #expect(info(file).st_mode & 0o7777 == 0o600)
    #expect(throws: DocumentError.writeFailed(String(cString: strerror(EEXIST)))) {
        try DocumentFile.createPrivate(file.path)
    }
}

@Test func savingKeepsInheritedAccessRulesTheFolderNoLongerHas() throws {
    let folder = try TemporaryFolder()
    _ = try run("/bin/chmod", "+a", "everyone allow read,file_inherit", folder.url.path)
    _ = try run("/bin/chmod", "+a", "group:nobody deny execute,file_inherit", folder.url.path)
    let file = try folder.file("a.md", "a")
    _ = try run("/bin/chmod", "-N", folder.url.path)
    _ = try run("/bin/chmod", "+a", "everyone allow readattr", file.path)
    let before = try accessList(file)
    try #require(before.count == 3 && before.filter { $0.contains("inherited") }.count == 2)
    let (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino
    // A mode of 0644 can depend on a rule that denies someone, so the rules must be there before the mode is.
    var beforeTheMode: [Substring]?
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, copyAttributes: {
        if $2 & COPYFILE_STAT != 0, let name = try? folder.names.first(where: { $0.hasSuffix(".tmp") }) {
            beforeTheMode = try? accessList(folder.url.appending(path: name))
        }
        return DocumentFile.copyAttributes(from: $0, to: $1, which: $2)
    })
    #expect(beforeTheMode == before)
    #expect(try accessList(file) == before)
    #expect(info(file).st_ino != inode)
}

// Contents must never stand under permissions meant for another group.
@Test func theTemporaryFileHasItsOwnerBeforeItsContentsAndItsModeAfter() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    chmod(file.path, 0o640)
    #expect(chown(file.path, getuid(), 12) == 0)
    let (buffer, stamp) = try loadAndEdit(file)
    var whileWriting = stat()
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, write: {
        fstat($0, &whileWriting)
        try DocumentFile.writeAll($0, $1)
    })
    #expect(whileWriting.st_gid == 12)
    #expect(whileWriting.st_mode & 0o7777 == 0o600)
    #expect(info(file).st_mode & 0o7777 == 0o640)
}

// A real file of this kind only comes about in a folder of that group, so the step is tested by itself.
@Test func anOwnerOrGroupThatCannotBeSetIsRefusedBeforeAnythingElse() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "")
    chmod(file.path, 0o600)
    var groups = [gid_t](repeating: 0, count: 64)
    let count = getgroups(64, &groups)
    try #require(count >= 0)
    var original = info(file)
    original.st_mode = S_IFREG | 0o640
    original.st_gid = try #require((1...).first { !groups[..<Int(count)].contains($0) && $0 != getgid() })
    let open = try FileHandle(forWritingTo: file)
    #expect(throws: DocumentError.notWritable) { try DocumentFile.takeOwner(of: original, for: open.fileDescriptor) }
    #expect(info(file).st_mode & 0o7777 == 0o600)
}

// The flag that marks such a file must not reach the new one, whose contents are not compressed.
@Test func aFileCompressedByTheSystemSavesNormally() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "")
    // An empty file with its contents in an attribute: magic, type 3, length, and 0xFF for "stored as is".
    let stored = bytes("fpmc") + Data([3, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0xFF]) + bytes("words")
    #expect(stored.withUnsafeBytes {
        setxattr(file.path, "com.apple.decmpfs", $0.baseAddress, $0.count, 0, XATTR_SHOWCOMPRESSION)
    } == 0)
    #expect(chflags(file.path, UInt32(UF_COMPRESSED)) == 0)
    try #require(info(file).st_flags & UInt32(UF_COMPRESSED) != 0)
    let (buffer, stamp) = try loadAndEdit(file)
    let saved = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: file) == bytes("Xwords"))
    #expect(try DocumentFile.load(file).1 == saved)
}

@Test func aFileChangedByAnotherAppIsLeftAloneUnlessForced() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "old")
    let (buffer, stamp) = try loadAndEdit(file)
    // The same length, so only the contents tell.
    try bytes("new").write(to: file)
    #expect(throws: DocumentError.changedOnDisk) { try DocumentFile.save(buffer, to: file, replacing: stamp) }
    #expect(try Data(contentsOf: file) == bytes("new"))
    try bytes("longer").write(to: file)
    #expect(throws: DocumentError.changedOnDisk) { try DocumentFile.save(buffer, to: file, replacing: stamp) }

    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: true)
    #expect(try Data(contentsOf: file) == bytes("Xold"))
    #expect(try folder.names == ["a.md"])
}

@Test func aTouchedOrReplacedFileWithTheSameContentsStillSaves() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    var (buffer, stamp) = try loadAndEdit(file)
    utimes(file.path, [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)])
    stamp = try DocumentFile.save(buffer, to: file, replacing: stamp)
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "Y")])
    try bytes("Xa").write(to: file, options: .atomic)
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: file) == bytes("YXa"))
}

@Test func savingADeletedFileNeedsForce() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    try FileManager.default.removeItem(at: file)
    #expect(throws: DocumentError.deleted) { try DocumentFile.save(buffer, to: file, replacing: stamp) }
    #expect(try folder.names == [])
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: true)
    #expect(try Data(contentsOf: file) == bytes("Xa"))
}

@Test func aNewFileDoesNotOverwriteAnExistingOneUnlessForced() throws {
    let folder = try TemporaryFolder()
    let new = try folder.file("new.md"), existing = try folder.file("existing.md", "a")
    let stamp = try DocumentFile.save(newBuffer("b"), to: new, replacing: nil)
    #expect(try DocumentFile.load(new).1 == stamp)
    let mask = umask(0)
    umask(mask)
    #expect(info(new).st_mode & 0o777 == 0o666 & ~mask)

    #expect(throws: DocumentError.changedOnDisk) { try DocumentFile.save(newBuffer("b"), to: existing, replacing: nil) }
    #expect(try Data(contentsOf: existing) == bytes("a"))
    _ = try DocumentFile.save(newBuffer("b"), to: existing, replacing: nil, force: true)
    #expect(try Data(contentsOf: existing) == bytes("b"))
}

@Test func aReadOnlyFileIsNeverWritten() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    chmod(file.path, 0o444)
    for force in [false, true] {
        #expect(throws: DocumentError.notWritable) {
            try DocumentFile.save(buffer, to: file, replacing: stamp, force: force)
        }
    }
    // Finder's "Locked".
    chmod(file.path, 0o644)
    chflags(file.path, UInt32(UF_IMMUTABLE))
    defer { chflags(file.path, 0) }
    #expect(try DocumentFile.load(file).isWritable == false)
    #expect(throws: DocumentError.notWritable) {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: true)
    }
    #expect(try Data(contentsOf: file) == bytes("a"))
    #expect(try folder.names == ["a.md"])
}

@Test func encodingErrorsComeBeforeAnythingIsWritten() throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appending(path: "a.md")
    try Data([0xE9]).write(to: file)
    var (buffer, stamp, _) = try DocumentFile.load(file)
    let clean = buffer
    var writes = 0
    func save(_ buffer: TextBuffer) throws {
        _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false) { _, _ in writes += 1 }
    }
    try buffer.apply([TextEdit(from: 0, to: 1, insert: "€😀")])
    #expect(throws: DocumentError.codec(.unencodable("😀"))) { try save(buffer) }
    buffer = clean
    try buffer.apply([TextEdit(from: 0, to: 1, insert: "Ã©")])
    #expect(throws: DocumentError.codec(.wouldBeReadDifferently)) { try save(buffer) }

    try Data([0xFF, 0xFE, 0x61]).write(to: file)
    (buffer, stamp, _) = try DocumentFile.load(file)
    #expect(!buffer.isReversible)
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "x")])
    #expect(throws: DocumentError.codec(.notReversible)) { try save(buffer) }
    #expect(writes == 0)
    #expect(try Data(contentsOf: file) == Data([0xFF, 0xFE, 0x61]))
}

// MARK: - Saving in place

@Test func aFileInAReadOnlyFolderIsWrittenInPlace() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a long line")
    try setAttribute("kept", on: file)
    var (buffer, stamp) = try loadAndEdit(file)
    chmod(folder.url.path, 0o500)
    let inode = info(file).st_ino
    try buffer.apply([TextEdit(from: 2, to: 12, insert: "")])
    stamp = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: file) == bytes("Xa"))
    #expect(info(file).st_ino == inode)
    #expect(attribute(of: file) == "kept")
    #expect(try DocumentFile.load(file).1 == stamp)

    #expect(throws: DocumentError.notWritable) {
        try DocumentFile.save(buffer, to: folder.file("new.md"), replacing: nil)
    }
}

@Test func hardLinksStayTogether() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let other = folder.url.appending(path: "b.md")
    #expect(link(file.path, other.path) == 0)
    let (buffer, stamp) = try loadAndEdit(file)
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp)
    #expect(try Data(contentsOf: other) == bytes("Xa"))
    #expect(info(file).st_ino == info(other).st_ino)
    #expect(try folder.names == ["a.md", "b.md"])
}

// A file of another owner can't be made without administrator rights, so the decision is tested by itself.
@Test func aCopyWithAnotherOwnerGroupOrModeMayNotReplaceTheFile() throws {
    let folder = try TemporaryFolder()
    let original = info(try folder.file("a.md", "a"))
    #expect(DocumentFile.canStandIn(original, for: original))
    var copy = original
    copy.st_uid += 1
    #expect(!DocumentFile.canStandIn(copy, for: original))
    copy = original
    copy.st_gid += 1
    #expect(!DocumentFile.canStandIn(copy, for: original))
    copy = original
    copy.st_mode ^= 0o020
    #expect(!DocumentFile.canStandIn(copy, for: original))
}

// MARK: - Failures and races

private let diskFull = DocumentError.writeFailed("disk full")

/// Writes some of the new bytes, then fails as a full disk would.
private func failHalfway(_ file: Int32, _ data: Data) throws {
    try DocumentFile.writeAll(file, data.prefix(data.count / 2))
    throw diskFull
}

@Test(arguments: [false, true])
func aFailedWriteLeavesTheOriginal(inPlace: Bool) throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "the original")
    if inPlace { #expect(link(file.path, folder.url.appending(path: "b.md").path) == 0) }
    var (buffer, stamp) = try loadAndEdit(file)
    // Longer than the original, so that half of it already covers all of the old bytes.
    try buffer.apply([TextEdit(from: 0, to: 0, insert: String(repeating: "new ", count: 100))])
    #expect(throws: diskFull) {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, write: failHalfway)
    }
    #expect(try Data(contentsOf: file) == bytes("the original"))
    #expect(try folder.names == (inPlace ? ["a.md", "b.md"] : ["a.md"]))
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp)
}

@Test func onlyARefusedMetadataCopyLeadsToWritingInPlace() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    var (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino
    for code in [ENOSPC, EIO] {
        #expect(throws: DocumentError.writeFailed(String(cString: strerror(code)))) {
            try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, copyAttributes: { _, _, _ in code })
        }
        #expect(try Data(contentsOf: file) == bytes("a"))
        #expect(try folder.names == ["a.md"])
    }
    for code in [EPERM, EACCES, ENOTSUP, EOPNOTSUPP] {
        try buffer.apply([TextEdit(from: 0, to: 0, insert: "Y")])
        stamp = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, copyAttributes: { _, _, _ in code })
        #expect(try Data(contentsOf: file) == buffer.encoded())
        #expect(info(file).st_ino == inode)
        #expect(try folder.names == ["a.md"])
    }
}

// USB sticks: exFAT and FAT answer EINVAL to a request for an access list. Only there may a plain open take over.
@Test(arguments: [
    (code: EINVAL, accessLists: 0, isCreated: true), (EINVAL, 1, false), (EINVAL, -1, false),
    (ENOTSUP, 0, true), (EOPNOTSUPP, 0, true), (EIO, 0, false),
])
func onlyADriveWithoutAccessListsGetsAPlainFile(code: Int32, accessLists: Int, isCreated: Bool) throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("private")
    var asked: [String] = []
    func create() throws -> Int32 {
        try DocumentFile.createPrivate(file.path, create: { _, _ in -code }, accessLists: {
            asked.append($0)
            return accessLists
        })
    }
    if isCreated {
        close(try create())
        #expect(info(file).st_mode & 0o7777 == 0o600)
    } else {
        #expect(throws: DocumentError.writeFailed(String(cString: strerror(code)))) { try create() }
        #expect(try folder.names == [])
    }
    // The file does not exist yet, so only its folder can be asked.
    #expect(asked.allSatisfy { $0 == folder.url.path })
    #expect(pathconf(folder.url.path, _PC_EXTENDED_SECURITY_NP) == 1)
}

/// Lets nothing in the folder be renamed or removed.
private func lock(_ folder: TemporaryFolder) { chflags(folder.url.path, UInt32(UF_IMMUTABLE)) }

// Network drives can report a timeout for a rename that did happen, and show the old name for a while.
@Test(arguments: [false, true])
func aRenameReportedAsFailedThatHappenedKeepsTheNewText(oldNameStillShows: Bool) throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    defer { chflags(folder.url.path, 0) }
    #expect {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, rename: {
            #expect(DocumentFile.moveFile(from: $0, to: $1) == 0)
            if oldNameStillShows {
                link($1, $0)
                lock(folder)
            }
            return ETIMEDOUT
        })
    } throws: {
        if case DocumentError.writeFailed(let reason) = $0 { reason.contains("may or may not") } else { false }
    }
    #expect(try Data(contentsOf: file) == bytes("Xa"))
}

@Test(arguments: [ETIMEDOUT, EIO, EROFS])
func anUncertainRenameIsNotFollowedByWritingInPlace(code: Int32) throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    #expect {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, rename: { _, _ in code })
    } throws: {
        if case DocumentError.writeFailed = $0 { true } else { false }
    }
    #expect(try Data(contentsOf: file) == bytes("a"))
    #expect(try folder.names == ["a.md"])
}

@Test(arguments: [EACCES, EPERM], [false, true])
func aRefusedRenameLeavesNoTextBehind(code: Int32, isLocked: Bool) throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    defer { chflags(folder.url.path, 0) }
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, rename: { _, _ in
        if isLocked { lock(folder) }
        return code
    })
    #expect(try Data(contentsOf: file) == bytes("Xa"))
    let left = try folder.names.filter { $0 != "a.md" }
    #expect(left.count == (isLocked ? 1 : 0))
    #expect(left.allSatisfy { info(folder.url.appending(path: $0)).st_size == 0 })
}

@Test func aFolderThatForbidsDeletingCollectsNoTemporaryFiles() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    _ = try run("/bin/chmod", "+a", "everyone deny delete_child", folder.url.path)
    defer { _ = try? run("/bin/chmod", "-N", folder.url.path) }
    var (buffer, stamp) = try loadAndEdit(file)
    for _ in 1...2 {
        try buffer.apply([TextEdit(from: 0, to: 0, insert: "Y")])
        stamp = try DocumentFile.save(buffer, to: file, replacing: stamp)
        #expect(try Data(contentsOf: file) == buffer.encoded())
        #expect(try folder.names == ["a.md"])
    }
}

@Test func aTemporaryFileThatCannotBeRemovedIsEmptied() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let (buffer, stamp) = try loadAndEdit(file)
    defer { chflags(folder.url.path, 0) }
    #expect(throws: diskFull) {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, write: {
            try DocumentFile.writeAll($0, $1)
            // A locked folder lets nothing be removed.
            chflags(folder.url.path, UInt32(UF_IMMUTABLE))
            throw diskFull
        })
    }
    let temporary = try #require(try folder.names.first { $0.hasSuffix(".tmp") })
    #expect(info(folder.url.appending(path: temporary)).st_size == 0)
    #expect(try Data(contentsOf: file) == bytes("a"))
}

@Test func theModeIsSetEvenIfTheSystemCopySkipsItSilently() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    chmod(file.path, 0o640)
    let (buffer, stamp) = try loadAndEdit(file)
    let inode = info(file).st_ino
    _ = try DocumentFile.save(buffer, to: file, replacing: stamp, force: false, copyAttributes: { _, _, _ in 0 })
    #expect(info(file).st_mode & 0o7777 == 0o640)
    #expect(info(file).st_ino != inode)
}

@Test func aFileThatCouldNotBeRestoredIsReported() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    #expect(link(file.path, folder.url.appending(path: "b.md").path) == 0)
    let (buffer, stamp) = try loadAndEdit(file)
    #expect {
        try DocumentFile.save(buffer, to: file, replacing: stamp, force: false) { target, _ in
            // From here on nothing can be written through this descriptor, the old contents included.
            let readOnly = open(file.path, O_RDONLY)
            dup2(readOnly, target)
            close(readOnly)
            throw diskFull
        }
    } throws: {
        if case DocumentError.writeFailed(let reason) = $0 { reason.contains("damaged") } else { false }
    }
}

@Test func aChangeWhileTheNewFileIsBeingWrittenIsNoticed() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "old"), new = try folder.file("new.md")
    let (buffer, stamp) = try loadAndEdit(file)
    for (url, stamp) in [(file, stamp), (new, nil)] as [(URL, FileStamp?)] {
        #expect(throws: DocumentError.changedOnDisk) {
            try DocumentFile.save(buffer, to: url, replacing: stamp, force: false) {
                try DocumentFile.writeAll($0, $1)
                try bytes("theirs").write(to: url)
            }
        }
        #expect(try Data(contentsOf: url) == bytes("theirs"))
    }
    #expect(try folder.names == ["a.md", "new.md"])
}
