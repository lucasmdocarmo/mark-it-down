import Foundation
import Testing
@testable import MarkITDownCore

private func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

private func makeFolder(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

@Test func newFilesGetExactlyTheNameThatWasAskedFor() throws {
    let folder = try TemporaryFolder()
    for name in ["notes.md", "data.json", "Makefile", ".env", "tar.gz.txt"] {
        let file = try FileOperations.newFile(in: folder.url, named: name)
        #expect(file.lastPathComponent == name)
        #expect(try text(file) == "")
    }
    let taken = folder.url.appending(path: "notes.md")
    try Data("mine".utf8).write(to: taken)
    #expect(throws: FileOperationError.exists("notes.md")) { try FileOperations.newFile(in: folder.url, named: "notes.md") }
    #expect(try text(taken) == "mine")
    for name in ["", " ", ".", "..", "a/b.md", "a:b.md", String(repeating: "x", count: 256)] {
        #expect(throws: FileOperationError.invalidName(name)) { try FileOperations.newFile(in: folder.url, named: name) }
    }
}

@Test func newItemsAreNumberedAndReplaceNothing() throws {
    let folder = try TemporaryFolder()
    let first = try FileOperations.newFile(in: folder.url)
    try Data("mine".utf8).write(to: first)
    #expect(first.lastPathComponent == "Untitled.md")
    #expect(try FileOperations.newFile(in: folder.url).lastPathComponent == "Untitled 2.md")
    try FileManager.default.createSymbolicLink(
        atPath: folder.url.appending(path: "Untitled 3.md").path, withDestinationPath: "nowhere")
    #expect(try FileOperations.newFile(in: folder.url).lastPathComponent == "Untitled 4.md")
    #expect(try text(first) == "mine")
    #expect(try FileOperations.newFolder(in: folder.url).lastPathComponent == "New Folder")
    #expect(try FileOperations.newFolder(in: folder.url).lastPathComponent == "New Folder 2")
}

@Test func duplicatesAreNumbered() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("name.md", "body")
    let first = try FileOperations.duplicate(file)
    #expect(first.lastPathComponent == "name copy.md")
    #expect(try text(first) == "body")
    #expect(try FileOperations.duplicate(file).lastPathComponent == "name copy 2.md")
    #expect(try FileOperations.duplicate(folder.file(".env", "")).lastPathComponent == ".env copy")

    let inner = folder.url.appending(path: "v1.2")
    try makeFolder(inner)
    try Data("x".utf8).write(to: inner.appending(path: "a.md"))
    let copy = try FileOperations.duplicate(inner)
    #expect(copy.lastPathComponent == "v1.2 copy")
    #expect(try text(copy.appending(path: "a.md")) == "x")
    #expect(try folder.names == [".env", ".env copy", "name copy 2.md", "name copy.md", "name.md", "v1.2", "v1.2 copy"])
}

@Test func renameReplacesNothing() throws {
    let folder = try TemporaryFolder()
    let a = try folder.file("a.md", "a"), b = try folder.file("b.md", "b")
    #expect(throws: FileOperationError.exists("b.md")) { try FileOperations.rename(a, to: "b.md") }
    #expect(throws: FileOperationError.exists("B.md")) { try FileOperations.rename(a, to: "B.md") }
    #expect(try text(a) == "a" && text(b) == "b")
    let c = try FileOperations.rename(a, to: "c.md")
    #expect(try c.lastPathComponent == "c.md" && text(c) == "a")
    #expect(try FileOperations.rename(c, to: "c.md") == c)
    #expect(try folder.names == ["b.md", "c.md"])
}

@Test func renamingOnlyTheCaseWorks() throws {
    let folder = try TemporaryFolder()
    let a = try folder.file("a.md", "a")
    #expect(try FileOperations.rename(a, to: "A.md").lastPathComponent == "A.md")
    #expect(try folder.names == ["A.md"])
}

/// A drive that knows no exclusive rename.
private let unsupported: FileOperations.ExclusiveRename = { _, _ in ENOTSUP }

@Test func renameWithoutExclusiveSupportStillReplacesNothing() throws {
    let folder = try TemporaryFolder()
    let a = try folder.file("a.md", "a")
    _ = try folder.file("b.md", "b")
    #expect(throws: FileOperationError.exists("b.md")) {
        try FileOperations.rename(a, to: "b.md", using: unsupported)
    }
    let upper = try FileOperations.rename(a, to: "A.md", using: unsupported)
    #expect(try folder.names == ["A.md", "b.md"])
    _ = try FileOperations.rename(upper, to: "c.md", using: unsupported)
    #expect(try folder.names == ["b.md", "c.md"])
}

@Test(arguments: ["", "  ", ".", "..", "a/b", "a:b", "a\u{0}b", "/\u{301}", String(repeating: "é", count: 128)])
func namesThatAreRefused(name: String) throws {
    let folder = try TemporaryFolder()
    let a = try folder.file("a.md", "a")
    #expect(throws: FileOperationError.invalidName(name)) { try FileOperations.rename(a, to: name) }
    #expect(try folder.names == ["a.md"])
}

@Test func theLongestNameIsAllowed() throws {
    let folder = try TemporaryFolder()
    let name = String(repeating: "a", count: 255)
    #expect(try FileOperations.rename(folder.file("a.md", ""), to: name).lastPathComponent == name)
}

@Test func moveReplacesNothingAndNeverGoesIntoItself() throws {
    let folder = try TemporaryFolder()
    let outer = folder.url.appending(path: "outer"), inner = outer.appending(path: "inner")
    try makeFolder(inner)
    let file = try folder.file("a.md", "a")
    try Data("other".utf8).write(to: outer.appending(path: "a.md"))
    #expect(throws: FileOperationError.exists("a.md")) { try FileOperations.move(file, into: outer) }
    #expect(try text(file) == "a" && text(outer.appending(path: "a.md")) == "other")
    #expect(throws: FileOperationError.intoItself) { try FileOperations.move(outer, into: outer) }
    #expect(throws: FileOperationError.intoItself) { try FileOperations.move(outer, into: inner) }
    // The same folder reached through a link.
    let link = folder.url.appending(path: "link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: inner.path)
    #expect(throws: FileOperationError.intoItself) { try FileOperations.move(outer, into: link) }
    #expect(try FileOperations.move(file, into: folder.url).path == file.path)

    let moved = try FileOperations.move(file, into: inner)
    #expect(try moved.path == inner.appending(path: "a.md").path && text(moved) == "a")
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

/// Another disk: nothing is renamed from one folder to another.
private let acrossDisks: FileOperations.ExclusiveRename = { from, to in
    (from as NSString).deletingLastPathComponent == (to as NSString).deletingLastPathComponent
        ? FileOperations.systemRename(from, to) : EXDEV
}

@Test func movingToAnotherDiskCopiesBeforeItRemoves() throws {
    let folder = try TemporaryFolder()
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source.appending(path: "sub"))
    try makeFolder(target)
    try Data("a".utf8).write(to: source.appending(path: "sub/a.md"))
    let moved = try FileOperations.move(source.appending(path: "sub"), into: target, using: acrossDisks)
    #expect(try text(moved.appending(path: "a.md")) == "a")
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path) == [])
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["sub"])
}

@Test func aFailedCopyToAnotherDiskKeepsTheOriginal() throws {
    let folder = try TemporaryFolder()
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source)
    try makeFolder(target)
    try Data("a".utf8).write(to: source.appending(path: "a.md"))
    try Data("b".utf8).write(to: source.appending(path: "b.md"))
    #expect(chmod(source.appending(path: "b.md").path, 0) == 0)
    #expect(throws: (any Error).self) { try FileOperations.move(source, into: target, using: acrossDisks) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path).sorted() == ["a.md", "b.md"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [])
}

@Test func trashHandsTheItemToTheTrashingStep() throws {
    let folder = try TemporaryFolder()
    let file = try folder.file("a.md", "a"), bin = folder.url.appending(path: "bin")
    try makeFolder(bin)
    // A stand-in: a test must put nothing in the owner's Trash.
    let trashed = try FileOperations.trash(file) { url in
        let there = bin.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: there)
        return there
    }
    #expect(try text(trashed) == "a")
    #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func errorsCanBeShown() {
    #expect(FileOperationError.exists("a.md").localizedDescription == "An item named “a.md” already exists here.")
    #expect(FileOperationError.bothExist("a.md").localizedDescription
        == "“a.md” was copied, but the original was not removed. Both exist and may differ, so compare them before "
        + "you delete either.")
    #expect(FileOperationError.partlyRemoved("d").localizedDescription
        == "“d” was copied in full, but only part of the original could be removed. Keep the copy.")
    #expect(FileOperationError.incompleteDuplicate("a copy.md").localizedDescription
        == "“a copy.md” was made, but without its lock or all of its access rules.")
}

private func lock(_ url: URL) { #expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0) }

private func isLocked(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) != 0
}

/// Without this the temporary folder cannot be removed. Item by item, links not followed.
private func unlock(_ folder: TemporaryFolder) {
    func open(_ path: String) {
        lchflags(path, 0)
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        setRule(path, nil)
        if info.st_mode & S_IFMT != S_IFLNK { chmod(path, info.st_mode | S_IRWXU) }
    }
    open(folder.url.path)
    let paths = FileManager.default.enumerator(atPath: folder.url.path)
    while let path = paths?.nextObject() as? String { open(folder.url.path + "/" + path) }
}

/// One access rule for everyone, such as "deny:delete", or none.
private func setRule(_ path: String, _ rule: String?) {
    let everyone = "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:"
    let list = rule.map { acl_from_text("!#acl 1\n" + everyone + $0 + "\n") } ?? acl_init(0)
    guard let list else { return }
    defer { acl_free(UnsafeMutableRawPointer(list)) }
    let result = acl_set_link_np(path, ACL_TYPE_EXTENDED, list)
    if rule != nil { #expect(result == 0) }
}

private func rules(_ url: URL) -> String {
    guard let list = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else { return "" }
    defer { acl_free(UnsafeMutableRawPointer(list)) }
    guard let text = acl_to_text(list, nil) else { return "" }
    defer { acl_free(text) }
    return String(cString: text)
}

private func leftovers(_ folder: TemporaryFolder) -> [String] {
    let paths = FileManager.default.enumerator(atPath: folder.url.path)?.allObjects as? [String] ?? []
    return paths.filter { $0.contains(".markitdown-") }
}

/// Every item below the folder.
private func everything(_ folder: TemporaryFolder) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted()
}

private func modified(_ url: URL) -> [Int] {
    var info = stat()
    lstat(url.path, &info)
    return [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
}

@Test func aLockedItemCanBeDuplicatedAndStaysLocked() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let file = try folder.file("a.md", "a")
    lock(file)
    // Twice: the second has to get past the first one's name.
    for name in ["a copy.md", "a copy 2.md"] {
        let copy = try FileOperations.duplicate(file)
        #expect(copy.lastPathComponent == name)
        #expect(isLocked(copy))
    }
    let inner = folder.url.appending(path: "d")
    try makeFolder(inner)
    let held = inner.appending(path: "held.md")
    try Data().write(to: held)
    lock(held)
    lock(inner)
    let copy = try FileOperations.duplicate(inner)
    #expect(isLocked(copy) && isLocked(copy.appending(path: "held.md")))
    #expect(try !everything(folder).contains { $0.contains(".markitdown-") })
}

@Test func aFailedDuplicateOfAFolderHoldingLockedItemsLeavesNothing() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let inner = folder.url.appending(path: String(repeating: "n", count: 252))
    try makeFolder(inner)
    let held = inner.appending(path: "held.md")
    try Data().write(to: held)
    lock(held)
    // " copy" makes the name too long, after the copy is made.
    #expect(throws: (any Error).self) { try FileOperations.duplicate(inner) }
    #expect(try folder.names == [inner.lastPathComponent])
}

@Test(arguments: [false, true])
func aLockedItemIsNotMovedToAnotherDisk(holdsIt: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source.appending(path: "d"))
    try makeFolder(target)
    let file = source.appending(path: "d/.hidden")
    try Data().write(to: file)
    lock(file)
    let before = try everything(folder), written = modified(target)
    #expect(throws: (any Error).self) {
        try FileOperations.move(holdsIt ? source.appending(path: "d") : file, into: target, using: acrossDisks)
    }
    #expect(try everything(folder) == before)
    // Not even for a moment.
    #expect(modified(target) == written)
}

@Test(arguments: ["a.md", "sub/new.md", ".new"])
func aSaveDuringAMoveToAnotherDiskKeepsTheSource(saved: String) throws {
    let folder = try TemporaryFolder()
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source.appending(path: "sub"))
    try makeFolder(target)
    try Data("old".utf8).write(to: source.appending(path: "a.md"))
    let file = source.appending(path: saved).path
    // The second rename comes after the copy is made.
    let savingMeanwhile: FileOperations.ExclusiveRename = { from, to in
        if (from as NSString).lastPathComponent.hasPrefix(".markitdown-") {
            FileManager.default.createFile(atPath: file, contents: Data("new".utf8))
        }
        return acrossDisks(from, to)
    }
    #expect(throws: FileOperationError.bothExist("source")) {
        try FileOperations.move(source, into: target, using: savingMeanwhile)
    }
    #expect(try text(URL(filePath: file)) == "new")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["source"])
}

@Test func aLinkedFolderIsActedOnAsTheLink() throws {
    let folder = try TemporaryFolder()
    let target = folder.url.appending(path: "target")
    try makeFolder(target)
    try FileManager.default.createSymbolicLink(
        atPath: folder.url.appending(path: "link").path, withDestinationPath: target.path)
    let node = try #require(FolderLister.children(of: folder.url, ListingOptions()).first { $0.name == "link" })
    var received: URL?
    _ = try FileOperations.trash(node.url) { url in
        received = url
        return url
    }
    // With a slash at the end, the system would act on the folder the link points to.
    #expect(received?.absoluteString.hasSuffix("/link") == true)
    _ = try FileOperations.duplicate(node.url)
    _ = try FileOperations.rename(node.url, to: "renamed")
    #expect(try FileManager.default.destinationOfSymbolicLink(
        atPath: folder.url.appending(path: "renamed").path) == target.path)
    #expect(try folder.names == ["link copy", "renamed", "target"])
}

@Test func nothingIsCopiedIntoAnAppendOnlyFolder() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let file = try folder.file("a.md", "a")
    #expect(chflags(folder.url.path, UInt32(UF_APPEND)) == 0)
    #expect(throws: (any Error).self) { try FileOperations.duplicate(file) }
    #expect(try folder.names == ["a.md"])
}

@Test func linksAndEmptyFoldersMoveToAnotherDiskAsTheyAre() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    let kept = folder.url.appending(path: "kept")
    for url in [source.appending(path: "d/empty"), target, kept] { try makeFolder(url) }
    try Data().write(to: kept.appending(path: "locked.md"))
    lock(kept.appending(path: "locked.md"))
    for (name, to) in [("d/to-folder", kept.path), ("d/broken", "nowhere"), ("bare", kept.path)] {
        try FileManager.default.createSymbolicLink(
            atPath: source.appending(path: name).path, withDestinationPath: to)
    }
    // What a link points to stays where it is, so its lock is no reason to refuse.
    _ = try FileOperations.move(source.appending(path: "d"), into: target, using: acrossDisks)
    _ = try FileOperations.move(source.appending(path: "bare"), into: target, using: acrossDisks)
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path) == [])
    #expect(try FileManager.default.destinationOfSymbolicLink(
        atPath: target.appending(path: "bare").path) == kept.path)
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.appending(path: "d").path).sorted()
        == ["broken", "empty", "to-folder"])
}

/// An item of the given shape at `source/item`, and the one in it that carries the rule.
private func ruled(_ shape: String, in folder: TemporaryFolder) throws -> (item: URL, carrier: URL) {
    let source = folder.url.appending(path: "source")
    try makeFolder(source)
    try makeFolder(folder.url.appending(path: "target"))
    let item = source.appending(path: "item")
    if shape == "file" {
        try Data("x".utf8).write(to: item)
        setRule(item.path, "deny:delete")
        return (item, item)
    }
    try makeFolder(item)
    let inner = item.appending(path: "inner")
    try Data("x".utf8).write(to: inner)
    let carrier = shape == "folder" ? item : inner
    setRule(carrier.path, "deny:delete")
    return (item, carrier)
}

@Test(arguments: ["file", "folder", "holding"])
func anItemThatMayNotBeDeletedCanBeDuplicated(shape: String) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (item, carrier) = try ruled(shape, in: folder)
    let wanted = rules(carrier)
    let copy = try FileOperations.duplicate(item)
    #expect(leftovers(folder) == [])
    #expect(rules(shape == "holding" ? copy.appending(path: "inner") : copy) == wanted)
    #expect(rules(carrier) == wanted)
}

@Test(arguments: ["file", "folder", "holding"])
func anItemThatMayNotBeDeletedIsNotMovedToAnotherDisk(shape: String) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (item, _) = try ruled(shape, in: folder)
    let before = try everything(folder), target = folder.url.appending(path: "target")
    let written = modified(target)
    #expect(throws: (any Error).self) { try FileOperations.move(item, into: target, using: acrossDisks) }
    #expect(try everything(folder) == before)
    #expect(modified(target) == written)
}

@Test(arguments: [false, true])
func aFolderThatForbidsDeletingItsItemsStillTakesACopy(holdsFolder: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source)
    try makeFolder(target)
    let item = source.appending(path: "item"), twin = source.appending(path: "twin")
    for url in [item, twin] {
        if holdsFolder { try makeFolder(url) } else { try Data("x".utf8).write(to: url) }
    }
    setRule(target.path, "deny:delete_child")
    _ = try FileOperations.move(twin, into: target, using: acrossDisks)
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["twin"])
    #expect(rules(target.appending(path: "twin")) == "")
    // The same for a copy made next to the original.
    setRule(source.path, "deny:delete_child")
    let copy = try FileOperations.duplicate(item)
    #expect(copy.lastPathComponent == "item copy")
    #expect(rules(copy) == "")
    #expect(leftovers(folder) == [])
    // From such a folder nothing can be removed, so nothing is copied.
    let before = try everything(folder)
    #expect(throws: (any Error).self) { try FileOperations.move(item, into: folder.url, using: acrossDisks) }
    #expect(try everything(folder) == before)
}

@Test func duplicatingThroughALinkIntoAnAppendOnlyFolderCopiesNothing() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let real = folder.url.appending(path: "real")
    try makeFolder(real)
    try Data().write(to: real.appending(path: "a.md"))
    let link = folder.url.appending(path: "link")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: real.path)
    #expect(chflags(real.path, UInt32(UF_APPEND)) == 0)
    #expect(throws: (any Error).self) { try FileOperations.duplicate(link.appending(path: "a.md")) }
    #expect(leftovers(folder) == [])
}

@Test func aDriveWithoutFlagsStillDuplicates() throws {
    let folder = try TemporaryFolder()
    let copy = try FileOperations.duplicate(folder.file("a.md", "a")) { _, _ in ENOTSUP }
    #expect(try text(copy) == "a")
}

@Test(arguments: ["locked", "append-only", "deny delete", "unreadable inside", "holds a link"])
func noOperationLeavesAHiddenCopy(shape: String) throws {
    for duplicates in [true, false] {
        let folder = try TemporaryFolder()
        defer { unlock(folder) }
        let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
        let item = source.appending(path: "item"), inner = item.appending(path: "inner")
        try makeFolder(item)
        try makeFolder(target)
        try Data("x".utf8).write(to: inner)
        switch shape {
        case "locked": lock(inner); lock(item)
        case "append-only": #expect(chflags(item.path, UInt32(UF_APPEND)) == 0)
        case "deny delete": setRule(inner.path, "deny:delete"); setRule(item.path, "deny:delete")
        case "unreadable inside": #expect(chmod(inner.path, 0) == 0); setRule(item.path, "deny:delete")
        default:
            try FileManager.default.createSymbolicLink(
                atPath: item.appending(path: "link").path, withDestinationPath: target.path)
        }
        // Whether it works or not is for the other tests.
        if duplicates {
            _ = try? FileOperations.duplicate(item)
        } else {
            _ = try? FileOperations.move(item, into: target, using: acrossDisks)
        }
        #expect(leftovers(folder) == [])
    }
}

/// A drive whose access lists cannot be written: what writing says, and what `pathconf` says.
private func refusing(_ code: Int32, support: Int = 0) -> FileOperations.AccessLists {
    FileOperations.AccessLists(set: { _, _ in code }, support: { _ in support })
}

@Test(arguments: [(ENOTSUP, 1), (EOPNOTSUPP, 1), (EINVAL, 0)])
func aDriveWithoutAccessListsStillTakesAnItemThatHasRules(code: Int32, support: Int) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let target = folder.url.appending(path: "target")
    try makeFolder(target)
    let file = try folder.file("a.md", "a")
    setRule(file.path, "allow:read")
    let lists = refusing(code, support: support)
    let copy = try FileOperations.duplicate(file, lists: lists)
    #expect(try text(copy) == "a")
    let moved = try FileOperations.move(file, into: target, using: acrossDisks, lists: lists)
    #expect(try text(moved) == "a")
    #expect(leftovers(folder) == [])
}

@Test(arguments: [(EPERM, 0), (EINVAL, 1)])
func aDriveWithAccessListsStillFails(code: Int32, support: Int) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let target = folder.url.appending(path: "target")
    try makeFolder(target)
    let file = try folder.file("a.md", "a")
    setRule(file.path, "allow:read")
    let lists = refusing(code, support: support), before = try everything(folder)
    #expect(throws: (any Error).self) { try FileOperations.duplicate(file, lists: lists) }
    #expect(throws: (any Error).self) {
        try FileOperations.move(file, into: target, using: acrossDisks, lists: lists)
    }
    #expect(try everything(folder) == before)
}

private let inherited = "deny,inherited:writeextattr"

/// A folder whose items below the top have rules of their own, inherited ones, or none.
private func mixedRules(in folder: TemporaryFolder) throws -> (item: URL, names: [String]) {
    let item = folder.url.appending(path: "source/item")
    try makeFolder(item.appending(path: "sub"))
    for name in ["inner", "sub/deep", "sub/plain", "locked"] {
        try Data("x".utf8).write(to: item.appending(path: name))
    }
    for name in ["inner", "sub", "sub/deep", "locked"] { setRule(item.appending(path: name).path, inherited) }
    lock(item.appending(path: "locked"))
    return (item, ["inner", "sub", "sub/deep", "sub/plain", "locked"])
}

@Test(arguments: [true, false])
func everyItemInACopyHasTheRulesOfItsOriginal(duplicates: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let target = folder.url.appending(path: "target")
    try makeFolder(target)
    let (item, names) = try mixedRules(in: folder)
    // A lock would stop the move.
    if !duplicates { #expect(chflags(item.appending(path: "locked").path, 0) == 0) }
    let wanted = names.map { rules(item.appending(path: $0)) }
    #expect(wanted[0].contains("inherited"))
    // What the new place hands down is not part of the original.
    setRule((duplicates ? item.deletingLastPathComponent() : target).path,
            "allow,file_inherit,directory_inherit:read")
    let copy = duplicates
        ? try FileOperations.duplicate(item)
        : try FileOperations.move(item, into: target, using: acrossDisks)
    #expect(names.map { rules(copy.appending(path: $0)) } == wanted)
    #expect(rules(copy) == "")
    if duplicates { #expect(isLocked(copy.appending(path: "locked"))) }
    #expect(leftovers(folder) == [])
}

/// The name that an item has now, however a step reaches it.
private func name(of item: FileOperations.Target) -> String {
    switch item {
    case .path(let path): return (path as NSString).lastPathComponent
    case .descriptor(let file):
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &path) == 0 else { return "" }
        let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return (String(decoding: bytes, as: UTF8.self) as NSString).lastPathComponent
    }
}

/// Runs `first` before the list of the named item is written. What that returns, unless nil, is the outcome.
private func writingLists(
    at wanted: @escaping @Sendable (String) -> Bool, first: @escaping @Sendable () -> Int32?
) -> FileOperations.AccessLists {
    let system = FileOperations.AccessLists()
    return FileOperations.AccessLists(
        set: { item, list in (wanted(name(of: item)) ? first() : nil) ?? system.set(item, list) },
        support: { _ in 1 })
}

/// Writing the list of the named item fails, on a drive that has lists.
private func failing(at name: String) -> FileOperations.AccessLists {
    writingLists(at: { $0 == name }, first: { EPERM })
}

@Test func innerRulesThatCannotBeGivenLeaveNoItem() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let target = folder.url.appending(path: "target")
    try makeFolder(target)
    let (item, _) = try mixedRules(in: folder)
    #expect(chflags(item.appending(path: "locked").path, 0) == 0)
    setRule(item.path, inherited)
    let before = try everything(folder), wanted = rules(item)
    #expect(throws: (any Error).self) { try FileOperations.duplicate(item, lists: failing(at: "deep")) }
    #expect(throws: (any Error).self) {
        try FileOperations.move(item, into: target, using: acrossDisks, lists: failing(at: "deep"))
    }
    #expect(try everything(folder) == before)
    #expect(rules(item) == wanted)
}

// MARK: - Once a copy has its final name

/// `a.md` with an access rule, in `source`, and an empty `target`.
private func fileToCopy(in folder: TemporaryFolder) throws -> (file: URL, target: URL) {
    let source = folder.url.appending(path: "source"), target = folder.url.appending(path: "target")
    try makeFolder(source)
    try makeFolder(target)
    let file = source.appending(path: "a.md")
    try Data("mine".utf8).write(to: file)
    setRule(file.path, "allow:read")
    return (file, target)
}

/// Another program's file takes the place of what is at `url`. Only the first call does anything.
private func replace(_ url: URL, locked: Bool = true) {
    if (try? text(url)) == "theirs" { return }
    let new = url.deletingLastPathComponent().appending(path: "theirs").path
    #expect(FileManager.default.createFile(atPath: new, contents: Data("theirs".utf8)))
    setRule(new, "deny:write")
    #expect(Darwin.rename(new, url.path) == 0)
    if locked { lock(url) }
}

private func isTheirs(_ url: URL, locked: Bool = true) throws -> Bool {
    try text(url) == "theirs" && rules(url).contains("deny:write") && !rules(url).contains("allow")
        && isLocked(url) == locked
}

@Test(arguments: ["rules", "lock"], [true, false])
func anItemThatTakesADuplicatesNameIsUntouched(step: String, fails: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, _) = try fileToCopy(in: folder)
    lock(file)
    let copy = file.deletingLastPathComponent().appending(path: "a copy.md")
    // Unlocked where a lock is what would be put on it.
    let isRulesStep = step == "rules"
    let meanwhile: @Sendable () -> Int32? = {
        replace(copy, locked: isRulesStep)
        return fails ? EPERM : nil
    }
    let lists = isRulesStep
        ? writingLists(at: { $0 == "a copy.md" }, first: meanwhile) : FileOperations.AccessLists()
    let setFlags: FileOperations.SetFlags = { item, flags in
        let isStep = !isRulesStep && name(of: item) == "a copy.md"
        return (isStep ? meanwhile() : nil) ?? FileOperations.systemSetFlags(item, flags)
    }
    if fails {
        #expect(throws: FileOperationError.incompleteDuplicate("a copy.md")) {
            try FileOperations.duplicate(file, setting: setFlags, lists: lists)
        }
    } else {
        _ = try FileOperations.duplicate(file, setting: setFlags, lists: lists)
    }
    #expect(try isTheirs(copy, locked: isRulesStep))
    #expect(try text(file) == "mine" && isLocked(file))
    #expect(leftovers(folder) == [])
}

@Test(arguments: [true, false])
func anItemThatTakesAMovedItemsNameIsUntouched(fails: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, target) = try fileToCopy(in: folder)
    let moved = target.appending(path: "a.md")
    let lists = writingLists(at: { $0 == "a.md" }, first: {
        replace(moved)
        return fails ? EPERM : nil
    })
    #expect(throws: FileOperationError.bothExist("a.md")) {
        try FileOperations.move(file, into: target, using: acrossDisks, lists: lists)
    }
    #expect(try isTheirs(moved))
    #expect(try text(file) == "mine" && rules(file).contains("allow:read"))
    #expect(leftovers(folder) == [])
}

/// A copy that cannot be opened is only known by its number on the drive.
@Test(arguments: [true, false])
func aCopyThatCannotBeOpenedIsRecognised(replaced: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, _) = try fileToCopy(in: folder)
    lock(file)
    let source = file.deletingLastPathComponent(), copy = source.appending(path: "a copy.md")
    let system = FileOperations.AccessLists()
    let lists = FileOperations.AccessLists(set: { item, list in
        if case .path(let path) = item, name(of: item).hasPrefix(".markitdown-") { chmod(path, 0) }
        if replaced, name(of: item) == "a copy.md" {
            replace(copy, locked: false)
            return 0
        }
        return system.set(item, list)
    })
    if replaced {
        #expect(throws: FileOperationError.incompleteDuplicate("a copy.md")) {
            try FileOperations.duplicate(file, lists: lists)
        }
        #expect(try isTheirs(copy, locked: false))
    } else {
        _ = try FileOperations.duplicate(file, lists: lists)
        #expect(isLocked(copy) && rules(copy) == rules(file))
    }
}

@Test(arguments: ["source", "target"], [true, false])
func aSaveJustBeforeTheOriginalIsRemovedKeepsBoth(place: String, replaces: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, target) = try fileToCopy(in: folder)
    let moved = target.appending(path: "a.md"), saved = place == "source" ? file : moved
    let savingAfterwards: FileOperations.ExclusiveRename = { from, to in
        let code = acrossDisks(from, to)
        if code == 0 {
            if replaces { replace(saved) } else { try? Data("new".utf8).write(to: saved) }
        }
        return code
    }
    #expect(throws: FileOperationError.bothExist("a.md")) {
        try FileOperations.move(file, into: target, using: savingAfterwards)
    }
    #expect(try replaces ? isTheirs(saved) : text(saved) == "new")
    #expect(try text(place == "source" ? moved : file) == "mine")
}

/// Seen through such a link the two are equal, but only one is left.
@Test func aMovedItemReplacedByALinkToTheOriginalKeepsTheOriginal() throws {
    let folder = try TemporaryFolder()
    let (file, target) = try fileToCopy(in: folder)
    let moved = target.appending(path: "a.md").path
    let linkingAfterwards: FileOperations.ExclusiveRename = { from, to in
        let code = acrossDisks(from, to)
        if code == 0 {
            unlink(moved)
            symlink(file.path, moved)
        }
        return code
    }
    #expect(throws: FileOperationError.bothExist("a.md")) {
        try FileOperations.move(file, into: target, using: linkingAfterwards)
    }
    #expect(try text(file) == "mine")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: moved) == file.path)
}

@Test func aSaveWhileTheCopyIsHiddenLeavesNoCopy() throws {
    let folder = try TemporaryFolder()
    let (file, target) = try fileToCopy(in: folder)
    let lists = writingLists(at: { $0.hasPrefix(".markitdown-") }, first: {
        try? Data("new".utf8).write(to: file)
        return nil
    })
    #expect(throws: FileOperationError.changed("a.md")) {
        try FileOperations.move(file, into: target, using: acrossDisks, lists: lists)
    }
    #expect(try text(file) == "new")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [])
}

@Test(arguments: ["rules", "lock"])
func aDuplicateWithoutItsRulesOrLockStays(missing: String) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, _) = try fileToCopy(in: folder)
    lock(file)
    let copy = file.deletingLastPathComponent().appending(path: "a copy.md")
    let setFlags: FileOperations.SetFlags = { item, flags in
        missing == "lock" && name(of: item) == "a copy.md" ? EPERM : FileOperations.systemSetFlags(item, flags)
    }
    #expect(throws: FileOperationError.incompleteDuplicate("a copy.md")) {
        try FileOperations.duplicate(
            file, setting: setFlags, lists: missing == "rules" ? failing(at: "a copy.md") : .init())
    }
    #expect(try text(copy) == "mine" && text(file) == "mine")
    // One failing is no reason to leave out the other.
    #expect(isLocked(copy) == (missing == "rules"))
    #expect((rules(copy) == rules(file)) == (missing == "lock"))
    // The rule that let the copy be renamed may be left, but it is for the current user only.
    #expect(!rules(copy).contains("everyone") || missing == "lock")
    #expect(leftovers(folder) == [])
}

@Test(arguments: ["rules", "removal"], [false, true])
func aMoveThatFailsAtTheEndKeepsBoth(failure: String, isFolder: Bool) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, target) = try fileToCopy(in: folder)
    // The file itself, or the folder that holds it.
    let item = isFolder ? file.deletingLastPathComponent() : file
    let name = item.lastPathComponent, copy = target.appending(path: isFolder ? "source/a.md" : "a.md")
    if isFolder { setRule(item.path, "allow:read") }
    let lockingAfterwards: FileOperations.ExclusiveRename = { from, to in
        let code = acrossDisks(from, to)
        if code == 0, failure == "removal" { lock(item) }
        return code
    }
    #expect(throws: FileOperationError.bothExist(name)) {
        try FileOperations.move(
            item, into: target, using: lockingAfterwards, lists: failure == "rules" ? failing(at: name) : .init())
    }
    #expect(try text(file) == "mine" && text(copy) == "mine")
    #expect(leftovers(folder) == [])
}

@Test(arguments: [1, 8])
func aFolderOfWhichOnlyPartCouldBeRemovedIsReportedAsSuch(count: Int) throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let item = folder.url.appending(path: "source/item"), target = folder.url.appending(path: "target")
    try makeFolder(item)
    try makeFolder(target)
    let names = (1...count).map { "\($0).md" }
    for name in names { try Data(name.utf8).write(to: item.appending(path: name)) }
    let lockingAfterwards: FileOperations.ExclusiveRename = { from, to in
        let code = acrossDisks(from, to)
        // The last in the folder's own order, in which the items are removed.
        if code == 0, let last = FileManager.default.enumerator(atPath: item.path)?.allObjects.last as? String {
            lock(item.appending(path: last))
        }
        return code
    }
    #expect(throws: count == 1 ? FileOperationError.bothExist("item") : .partlyRemoved("item")) {
        try FileOperations.move(item, into: target, using: lockingAfterwards)
    }
    let left = try FileManager.default.contentsOfDirectory(atPath: item.path)
    #expect(count == 1 ? left == names : !left.isEmpty && left.count < count)
    for name in names { #expect(try text(target.appending(path: "item/" + name)) == name) }
}

@Test func theTemporaryRuleIsForTheCurrentUserOnly() throws {
    let rule = try #require(DocumentFile.mayDelete())
    defer { acl_free(UnsafeMutableRawPointer(rule)) }
    let text = try #require(acl_to_text(rule, nil))
    defer { acl_free(text) }
    let lines = String(cString: text).split(separator: "\n").dropFirst()
    #expect(lines.count == 1)
    #expect(lines.first?.hasPrefix("user:") == true && lines.first?.hasSuffix(":\(geteuid()):allow:delete") == true)
}

/// No account has this number.
private let nobody: uid_t = 4_999_999

@Test func withoutTheUsersIdentifierNothingIsCopied() throws {
    #expect(DocumentFile.mayDelete(user: nobody) == nil)
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, target) = try fileToCopy(in: folder)
    let lists = FileOperations.AccessLists(user: nobody), before = try everything(folder)
    #expect(throws: FileOperationError.system(EPERM)) { try FileOperations.duplicate(file, lists: lists) }
    #expect(throws: FileOperationError.system(EPERM)) {
        try FileOperations.move(file, into: target, using: acrossDisks, lists: lists)
    }
    #expect(try everything(folder) == before)
}

@Test func aFolderThatForbidsDeletingItsItemsStillTakesACopyOfALink() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, target) = try fileToCopy(in: folder)
    let source = file.deletingLastPathComponent(), wanted = rules(file)
    for name in ["link", "twin"] {
        try FileManager.default.createSymbolicLink(
            atPath: source.appending(path: name).path, withDestinationPath: file.path)
    }
    setRule(target.path, "deny:delete_child")
    let moved = try FileOperations.move(source.appending(path: "twin"), into: target, using: acrossDisks)
    setRule(source.path, "deny:delete_child")
    let copy = try FileOperations.duplicate(source.appending(path: "link"))
    for link in [moved, copy] {
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
        #expect(rules(link) == "")
    }
    #expect(rules(file) == wanted)
    #expect(leftovers(folder) == [])
}

@Test func aDuplicatedLinkIsLockedAndItsTargetIsNot() throws {
    let folder = try TemporaryFolder()
    defer { unlock(folder) }
    let (file, _) = try fileToCopy(in: folder)
    let link = folder.url.appending(path: "link"), wanted = rules(file)
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)
    // A rule that the folder hands down to the copy has to go again, through the link's own descriptor.
    setRule(folder.url.path, "allow,file_inherit:read")
    #expect(lchflags(link.path, UInt32(UF_IMMUTABLE)) == 0)
    let copy = try FileOperations.duplicate(link)
    #expect(isLocked(copy) && rules(copy) == "")
    #expect(!isLocked(file) && rules(file) == wanted)
}
