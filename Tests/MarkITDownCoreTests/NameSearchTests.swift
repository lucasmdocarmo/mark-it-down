import Foundation
import Testing
@testable import MarkITDownCore

private func write(_ folder: TemporaryFolder, _ path: String, _ contents: String = "") throws {
    let url = folder.url.appending(path: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contents.utf8).write(to: url)
}

private func search(_ folder: TemporaryFolder) async -> NameSearch {
    let search = NameSearch(root: folder.url)
    await search.refresh()
    return search
}

private func names(_ search: NameSearch, _ query: String, limit: Int = 50) async -> [String] {
    await search.find(query, limit: limit).map(\.lastPathComponent)
}

@Test func spreadLettersFindAndTheStartRanksFirst() async throws {
    let folder = try TemporaryFolder()
    try write(folder, "last-stop.md")
    try write(folder, "setup.md")
    let search = await search(folder)
    #expect(await names(search, "stp") == ["setup.md", "last-stop.md"])
    #expect(await names(search, "") == [])
    #expect(await names(search, "  ") == [])
    #expect(await names(search, "zz") == [])
    #expect(await names(search, "stp", limit: 1) == ["setup.md"])
    #expect(await names(search, "stp", limit: 0) == [])
}

@Test func startOfNameThenWordStartsThenTheRestThenThePath() async throws {
    let folder = try TemporaryFolder()
    // Longer names rank higher here, so that length cannot be what orders them.
    try write(folder, "go/x.md")
    try write(folder, "egxo.md")
    try write(folder, "my-great-outline.md")
    try write(folder, "getOverview-x.md")
    try write(folder, "go-is-a-very-long-name.md")
    let search = await search(folder)
    #expect(await names(search, "go")
        == ["go-is-a-very-long-name.md", "getOverview-x.md", "my-great-outline.md", "egxo.md", "x.md"])
}

@Test func equalRanksGoByLengthThenPath() async throws {
    let folder = try TemporaryFolder()
    try write(folder, "b/note.md")
    try write(folder, "a/note.md")
    try write(folder, "a/nt.md")
    let search = await search(folder)
    let found = await search.find("n")
    #expect(found.map { $0.pathComponents.suffix(2).joined(separator: "/") } == ["a/nt.md", "a/note.md", "b/note.md"])
}

@Test func caseAccentsAndTheirTwoSpellingsDoNotMatter() async throws {
    let folder = try TemporaryFolder()
    try write(folder, "Re\u{301}sume\u{301}.md")
    try write(folder, "Ação.md")
    let search = await search(folder)
    #expect(await names(search, "RESUME").count == 1)
    #expect(await names(search, "r\u{E9}sum\u{E9}").count == 1)
    #expect(await names(search, "acao").count == 1)
    #expect(await names(search, "ac\u{327}a\u{303}o").count == 1)
}

@Test func onlyTextFilesAndNotTheSkippedFolders() async throws {
    let folder = try TemporaryFolder()
    for path in ["keep.md", ".hidden.md", ".git/config.md", "node_modules/pkg/readme.md", ".dir/a.md",
                 "App.app/Contents/inside.md", "sub/Makefile"] {
        try write(folder, path)
    }
    try write(folder, "blob.dat", "\u{0}")
    let search = await search(folder)
    #expect(await names(search, "e").sorted() == ["Makefile", "keep.md"])
    #expect(await names(search, "md") == ["keep.md"])
    #expect(await names(search, "dat") == [])
}

@Test func linkedFoldersAreFollowedOnce() async throws {
    let folder = try TemporaryFolder(), outside = try TemporaryFolder()
    try write(folder, "real/inside.md")
    try write(outside, "far.md")
    func link(_ name: String, _ target: String) throws {
        try FileManager.default.createSymbolicLink(
            atPath: folder.url.appending(path: name).path, withDestinationPath: target)
    }
    try link("real/self", ".")
    try link("real/up", "..")
    try link("again", "real")
    try link("out1", outside.url.path)
    try link("out2", outside.url.path)
    let search = await search(folder)
    let found = await search.find("md")
    // The real folder's own path wins over the link that sorts before it.
    let paths = found.map { $0.pathComponents.suffix(2).joined(separator: "/") }.sorted()
    #expect(paths == ["out1/far.md", "real/inside.md"])
}

@Test func aCancelledRefreshKeepsTheOldList() async throws {
    let folder = try TemporaryFolder()
    try write(folder, "old.md")
    let search = await search(folder)
    try write(folder, "new.md")
    await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        await search.refresh()
    }.value
    #expect(await names(search, "md") == ["old.md"])
    await search.refresh()
    #expect(await names(search, "md").sorted() == ["new.md", "old.md"])
}

private func link(_ path: URL, to target: String) throws {
    try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: target)
}

@Test func aLinkToTheOpenFolderOrOneAroundItIsNotFollowed() async throws {
    let around = try TemporaryFolder(), outside = try TemporaryFolder()
    try write(around, "open/inside.md")
    try write(around, "sibling.md")
    try write(outside, "far.md")
    let root = around.url.appending(path: "open")
    try link(root.appending(path: "up"), to: around.url.path)
    try link(root.appending(path: "parent"), to: "..")
    try link(root.appending(path: "out"), to: outside.url.path)
    try link(outside.url.appending(path: "back"), to: around.url.path)
    let search = NameSearch(root: root)
    await search.refresh()
    #expect(await names(search, "md").sorted() == ["far.md", "inside.md"])
}

@Test func aLinkToSomethingSkippedIsSkipped() async throws {
    let folder = try TemporaryFolder(), outside = try TemporaryFolder()
    for path in ["node_modules/a.md", ".git/b.md", ".secret/c.md", ".d.md", "plain/e.md"] {
        try write(outside, path)
    }
    for (name, target) in [("deps", "node_modules"), ("git", ".git"), ("secret", ".secret"), ("d.md", ".d.md"),
                           ("plain", "plain")] {
        try link(folder.url.appending(path: name), to: outside.url.appending(path: target).path)
    }
    let search = await search(folder)
    #expect(await names(search, "md") == ["e.md"])
}

@Test func aLinkIntoASkippedFolderIsSkippedToo() async throws {
    let folder = try TemporaryFolder(), outside = try TemporaryFolder()
    for path in ["node_modules/pkg/a.md", ".git/sub/b.md", "App.app/Contents/c.md", "node_modules/pkg/d.md"] {
        try write(folder, path)
    }
    // Outside the open folder only the target's own name counts.
    try write(outside, "node_modules/pkg/far.md")
    for (name, target) in [("inner", "node_modules/pkg"), ("inner2", ".git/sub"), ("inner3", "App.app/Contents"),
                           ("d.md", "node_modules/pkg/d.md")] {
        try link(folder.url.appending(path: name), to: target)
    }
    try link(folder.url.appending(path: "out"), to: outside.url.appending(path: "node_modules/pkg").path)
    let search = await search(folder)
    #expect(await names(search, "md") == ["far.md"])
}
