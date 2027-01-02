import Foundation
import Testing
@testable import MarkITDownCore

@Test(arguments: ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mdx"])
func markdownExtensionsInAnyCase(ext: String) {
    #expect(TextKind.kind(ofName: "a.\(ext)") == .markdown)
    #expect(TextKind.kind(ofName: "A.B.\(ext.uppercased())") == .markdown)
}

@Test func kindsByName() {
    #expect(TextKind.kind(ofName: "a.svg") == .svg)
    #expect(TextKind.kind(ofName: "a.CSV") == .table(","))
    #expect(TextKind.kind(ofName: "a.tsv") == .table("\t"))
    #expect(TextKind.kind(ofName: "a.ts") == .code("TypeScript"))
    #expect(TextKind.kind(ofName: "a.swift") == .code("Swift"))
    #expect(TextKind.kind(ofName: "a.sty") == .code("LaTeX"))
    #expect(TextKind.kind(ofName: "a.bib") == .code("BibTeX"))
    #expect(TextKind.kind(ofName: "a.json") == .code("JSON"))
    #expect(TextKind.kind(ofName: "a.yml") == .code("YAML"))
    #expect(TextKind.kind(ofName: "Dockerfile") == .code("Dockerfile"))
    #expect(TextKind.kind(ofName: "Makefile") == .code("Makefile"))
    #expect(TextKind.kind(ofName: "LICENSE") == .plain)
    #expect(TextKind.kind(ofName: "a.log") == .plain)
    #expect(TextKind.kind(ofName: "a.unknown") == .plain)
}

@Test func kindsSurviveCoding() throws {
    let kinds: [DocumentKind] = [.markdown, .plain, .code("C++"), .svg, .table(","), .table("\t"), .table(":")]
    #expect(try JSONDecoder().decode([DocumentKind].self, from: JSONEncoder().encode(kinds)) == kinds)
}

@Test func textByNameTypeOrContent() throws {
    let folder = try TemporaryFolder()
    func write(_ name: String, _ bytes: [UInt8]) throws -> URL {
        let url = folder.url.appending(path: name)
        try Data(bytes).write(to: url)
        return url
    }
    #expect(TextKind.isText(try write("Makefile", Array("all:\n".utf8))))
    #expect(TextKind.isText(try write("LICENSE", Array("MIT".utf8))))
    #expect(TextKind.isText(try write("notes", Array("plain".utf8))))
    #expect(TextKind.isText(try write("empty", [])))
    #expect(TextKind.isText(try write("little.dat", [0xFF, 0xFE, 0x41, 0x00])))
    #expect(TextKind.isText(try write("big.dat", [0xFE, 0xFF, 0x00, 0x41])))
    // A PNG's start: the name says nothing, the content has zeros.
    #expect(!TextKind.isText(try write("x.dat", [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D])))
    // macOS calls .ts a video.
    #expect(TextKind.isText(try write("a.ts", [0x00])))
    // Only the first 8 KB are looked at.
    #expect(TextKind.isText(try write("late.dat", Array(repeating: 0x61, count: 8192) + [0])))
    #expect(!TextKind.isText(try write("early.dat", Array(repeating: 0x61, count: 8191) + [0])))
    #expect(!TextKind.isText(folder.url.appending(path: "missing.dat")))
    #expect(!TextKind.isText(folder.url))
}

@Test func aNamedPipeIsNotOpened() throws {
    let folder = try TemporaryFolder()
    let pipe = folder.url.appending(path: "pipe")
    #expect(mkfifo(pipe.path, 0o600) == 0)
    // Opening it without care waits for a writer for ever.
    #expect(!TextKind.isText(pipe))
}

@Test func aCloudFileThatIsNotDownloadedIsNotRead() {
    var info = stat()
    info.st_mode = S_IFREG | 0o600
    #expect(TextKind.mayRead(info))
    // Only the system can set this flag, so no real file can carry it in a test.
    info.st_flags = UInt32(SF_DATALESS)
    #expect(!TextKind.mayRead(info))
    info.st_flags = 0
    info.st_mode = S_IFIFO | 0o600
    #expect(!TextKind.mayRead(info))
}

@Test(arguments: ["pdf", "png", "mp3", "mp4", "zip", "exe", "dmg"])
func aKnownBinaryTypeIsNotTextWhateverItHolds(ext: String) throws {
    let folder = try TemporaryFolder()
    #expect(!TextKind.isText(try folder.file("x.\(ext)", "%PDF-1.7 no zero byte here")))
}

@Test func ourTableStillComesBeforeTheSystemType() throws {
    let folder = try TemporaryFolder()
    // `svg` is an image to the system, `go.mod` can be music.
    #expect(TextKind.isText(try folder.file("a.svg", "<svg/>")))
    #expect(TextKind.isText(try folder.file("go.mod", "module m\n")))
}

@Test func onlyAnExistingRegularFileIsText() throws {
    let folder = try TemporaryFolder()
    let inner = folder.url.appending(path: "folder.md")
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
    let pipe = folder.url.appending(path: "p.md")
    #expect(mkfifo(pipe.path, 0o600) == 0)
    #expect(!TextKind.isText(inner))
    #expect(!TextKind.isText(pipe))
    #expect(!TextKind.isText(folder.url.appending(path: "gone.md")))
    let link = folder.url.appending(path: "link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.file("real.md", ""))
    #expect(TextKind.isText(link))
}

@Test func aFinderAliasIsNeverTextButALinkIs() throws {
    let folder = try TemporaryFolder()
    let target = try folder.file("target.md", "# Text\n")
    let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile)
    for name in ["notes.md", "noextension"] {
        let alias = folder.url.appending(path: name)
        try URL.writeBookmarkData(bookmark, to: alias)
        #expect(!TextKind.isText(alias), "\(name)")
    }
    let link = folder.url.appending(path: "link.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    #expect(TextKind.isText(link))
    let listed = try FolderLister.children(of: folder.url, ListingOptions(allFiles: true))
    #expect(Set(listed.filter(\.isText).map(\.name)) == ["link.md", "target.md"])
    #expect(listed.count == 4)
}
