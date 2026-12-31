import Foundation
import Testing
@testable import MarkITDownCore

private let ignoresCase = (try? FileManager.default.temporaryDirectory
    .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false

private func realPath(_ url: URL) -> String {
    guard let path = realpath(url.path, nil) else { return "" }
    defer { free(path) }
    return String(cString: path)
}

private func link(_ at: URL, to target: URL) throws {
    try FileManager.default.createSymbolicLink(at: at, withDestinationURL: target)
}

@Test func aFileAndALinkToItAreOne() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("File.md", "a")
    let alias = try folder.file("alias.md")
    try link(alias, to: file)
    #expect(FileID(alias) == FileID(file))
    #expect(FileID(file).path == realPath(file))
}

@Test func aLinkedFolderOnTheWayIsResolved() throws {
    let folder = try TemporaryFolder()
    let inner = folder.url.appending(path: "Inner")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
    let alias = folder.url.appending(path: "alias")
    try link(alias, to: inner)
    // Both for what exists and for what does not exist yet.
    #expect(FileID(alias) == FileID(inner))
    #expect(FileID(alias.appending(path: "new/Note.md")) == FileID(inner.appending(path: "new/Note.md")))
}

@Test(.enabled(if: ignoresCase, "the disk with the temporary folder tells letter case apart"))
func anotherLetterCaseIsTheSameFileInTheDisksSpelling() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("File.md", "a")
    let other = try folder.file("FILE.MD")
    #expect(FileID(other) == FileID(file))
    #expect(FileID(other).url.lastPathComponent == "File.md")
}

@Test func accentsWrittenBothWaysAreOneFile() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("caf\u{E9}.md", "a")
    #expect(FileID(try folder.file("cafe\u{301}.md")) == FileID(file))
}

@Test func privateVarAndVarAreOne() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let long = realPath(file)
    try #require(long.hasPrefix("/private/var/"))
    #expect(FileID(URL(filePath: String(long.dropFirst("/private".count)))).path == long)
    #expect(FileID(URL(filePath: long)).path == long)
    #expect(FileID(URL(filePath: String(long.dropFirst("/private".count) + ".not"))).path == long + ".not")
}

@Test func thePathThroughTheDataVolumeIsTheSameFile() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a")
    let through = URL(filePath: "/System/Volumes/Data" + realPath(file))
    try #require(FileManager.default.fileExists(atPath: through.path))
    #expect(FileID(through) == FileID(file))
    #expect(FileID(through.deletingLastPathComponent().appending(path: "no.md"))
        == FileID(folder.url.appending(path: "no.md")))
}

@Test func aMissingFileHasAStableIDBelowTheFolderThatExists() throws {
    let folder = try TemporaryFolder()
    let missing = folder.url.appending(path: "Gone/Deeper/File.md")
    #expect(FileID(missing) == FileID(missing))
    #expect(FileID(missing).path == FileID(folder.url).path + "/Gone/Deeper/File.md")
}

@Test func linksThatLeadNowhereAreKeptAsGiven() throws {
    let folder = try TemporaryFolder()
    let dangling = try folder.file("dangling")
    try link(dangling, to: folder.url.appending(path: "nowhere"))
    let loop = try folder.file("loop")
    try link(loop, to: loop)
    #expect(FileID(dangling).path == FileID(folder.url).path + "/dangling")
    #expect(FileID(loop.appending(path: "a.md")).path == FileID(folder.url).path + "/loop/a.md")
}

@Test func aSavedIDKeepsItsPathWhateverTheDiskSays() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("File.md", "a")
    let alias = try folder.file("alias.md")
    try link(alias, to: file)
    let saved = Data(#"{"path":"\#(alias.path)"}"#.utf8)
    #expect(try JSONDecoder().decode(FileID.self, from: saved).path == alias.path)
}

@Test(arguments: ["https://example.com", "mailto:a@b.c", "/etc/hosts", "missing.md"])
func aURLThatIsNotAFileCannotBeTakenForOne(_ text: String) throws {
    let url = try #require(URL(string: text))
    let id = FileID(url)
    #expect(!id.path.hasPrefix("/"))
    #expect(id.path.hasSuffix(text))
    var session = AppSession()
    let w = session.newWindow(folder: url)
    session.switchFolder(w, to: URL(filePath: "/nonexistent"))
    session.switchFolder(w, to: url)
    session.setFavorite(url, true)
    #expect(session.windows.first?.current == id)
    #expect(session.windowFor(id) == nil)
}

@Test(arguments: ["file:", "file:missing.md"])
func aFileURLWithoutAnAbsolutePathIsTakenFromTheCurrentFolder(_ text: String) throws {
    let id = FileID(try #require(URL(string: text)))
    #expect(id.path.hasPrefix(FileID(URL(filePath: FileManager.default.currentDirectoryPath)).path))
}

@Test func aRelativeFileURLIsMadeAbsolute() {
    let here = FileID(URL(filePath: FileManager.default.currentDirectoryPath)).path
    #expect(FileID(URL(filePath: "no-such.md")).path == here + "/no-such.md")
}

@Test func goingBackUpFromAMissingPartResolvesWhatExists() throws {
    let folder = try TemporaryFolder()
    let inner = folder.url.appending(path: "Dir")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
    let file = inner.appending(path: "File.md")
    try Data("a".utf8).write(to: file)
    try link(try folder.file("alias"), to: inner)
    let through = folder.url.path + "/none/../alias/File.md"
    #expect(FileID(URL(filePath: through)) == FileID(file))
}

@Test func aSavedIDThatIsNotAnAbsolutePathIsRefusedAndSlashesAreTidied() throws {
    func decoded(_ path: String) throws -> String {
        try JSONDecoder().decode(FileID.self, from: Data(#"{"path":"\#(path)"}"#.utf8)).path
    }
    #expect(throws: DecodingError.self) { try decoded("") }
    #expect(throws: DecodingError.self) { try decoded("a/b") }
    #expect(try decoded("/a/b//") == "/a/b")
    #expect(try decoded("//") == "/")
}

@Test(arguments: ["https://example.com/a%20b?q=1", "mailto:a@b.c", "missing.md"])
func theURLOfAnIDThatIsNoFileIsTheOneItWasMadeFrom(_ text: String) throws {
    let url = try #require(URL(string: text))
    let id = FileID(url)
    #expect(id.url == url)
    #expect(FileID(id.url) == id)
}
