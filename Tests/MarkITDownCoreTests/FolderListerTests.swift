import Foundation
import Testing
@testable import MarkITDownCore

private func names(_ folder: TemporaryFolder, _ options: ListingOptions = ListingOptions()) throws -> [String] {
    try FolderLister.children(of: folder.url, options).map(\.name)
}

private func makeFolder(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

@Test func foldersFirstThenNaturalOrder() throws {
    let folder = try TemporaryFolder()
    for name in ["10.md", "2.md", "b.md", "A.md"] { _ = try folder.file(name, "") }
    for name in ["z", "item10", "item2"] { try makeFolder(folder.url.appending(path: name)) }
    #expect(try names(folder) == ["item2", "item10", "z", "2.md", "10.md", "A.md", "b.md"])
}

@Test func dotfilesAndOtherFilesOnlyWhenAsked() throws {
    let folder = try TemporaryFolder()
    _ = try folder.file("a.md", "")
    _ = try folder.file(".env", "")
    _ = try folder.file("x.dat", "\u{0}")
    _ = try folder.file(".blob", "\u{0}")
    try makeFolder(folder.url.appending(path: ".git"))
    #expect(try names(folder) == ["a.md"])
    #expect(try names(folder, ListingOptions(hidden: true)) == [".git", ".env", "a.md"])
    #expect(try names(folder, ListingOptions(allFiles: true)) == ["a.md", "x.dat"])
    #expect(try names(folder, ListingOptions(allFiles: true, hidden: true))
        == [".git", ".blob", ".env", "a.md", "x.dat"])
}

@Test func linksPackagesAndPipes() throws {
    let folder = try TemporaryFolder()
    let target = folder.url.appending(path: "real")
    try makeFolder(target)
    let file = try folder.file("a.md", "")
    let link = { (name: String, to: String) in
        try FileManager.default.createSymbolicLink(
            atPath: folder.url.appending(path: name).path, withDestinationPath: to)
    }
    try link("toFolder", target.path)
    try link("toFile.md", file.path)
    try link("broken.md", "nowhere")
    try makeFolder(folder.url.appending(path: "Some.app/Contents"))
    try link("toApp", folder.url.appending(path: "Some.app").path)
    #expect(mkfifo(folder.url.appending(path: "pipe.md").path, 0o600) == 0)

    let nodes = try FolderLister.children(of: folder.url, ListingOptions(allFiles: true))
    let found = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, [$0.isFolder, $0.isText]) })
    #expect(found == [
        "real": [true, false], "toFolder": [true, false],
        "a.md": [false, true], "toFile.md": [false, true], "broken.md": [false, false],
        "Some.app": [false, false], "toApp": [false, false], "pipe.md": [false, false],
    ])
    #expect(nodes.first { $0.name == "toFolder" }?.url.lastPathComponent == "toFolder")
}

@Test func anUnreadableFolderThrowsAndAnUnreadableEntryDoesNot() throws {
    let folder = try TemporaryFolder()
    let closed = folder.url.appending(path: "closed")
    try makeFolder(closed)
    let secret = try folder.file("secret", "text")
    #expect(chmod(secret.path, 0) == 0 && chmod(closed.path, 0) == 0)
    defer { chmod(closed.path, 0o700) }
    #expect(throws: (any Error).self) { try FolderLister.children(of: closed, ListingOptions()) }
    #expect(throws: (any Error).self) {
        try FolderLister.children(of: folder.url.appending(path: "missing"), ListingOptions())
    }
    #expect(try names(folder, ListingOptions(allFiles: true)) == ["closed", "secret"])
    #expect(try names(folder) == ["closed"])
}

private var timingWanted: Bool {
    #if DEBUG
    ProcessInfo.processInfo.environment["MARKITDOWN_TIMING"] != nil
    #else
    true
    #endif
}

@Test(.enabled(if: timingWanted))
func listingTwentyThousandFilesIsFast() throws {
    let folder = try TemporaryFolder()
    for number in 0..<20_000 {
        let file = open(folder.url.appending(path: "note \(number).md").path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        #expect(file >= 0)
        close(file)
    }
    var count = 0
    let time = try ContinuousClock().measure {
        count = try FolderLister.children(of: folder.url, ListingOptions()).count
    }
    print("Listing 20,000 files took \(time)")
    #expect(count == 20_000)
    #if !DEBUG
    #expect(time < .milliseconds(300))
    #endif
}
