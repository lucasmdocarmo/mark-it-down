import AppKit
import MarkITDownCore
import Testing
@testable import MarkITDown

/// A watched folder and what was reported about it.
@MainActor private final class Watched {
    let temporary = try! TemporaryFolder()
    let root: URL
    var reports: [(files: Set<FileID>, rootGone: Bool)] = []
    var watcher: DiskWatcher?
    private var marks = 0

    init() async throws {
        root = try temporary.folder("Parent/Root")
        watcher = DiskWatcher(root: root) { [unowned self] changed, rootGone in
            reports.append((Set(changed.map(FileID.init)), rootGone))
        }
        try await settle()
    }

    func file(_ name: String) -> URL { root.appending(path: name) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: file(name)) }

    func count(_ url: URL) -> Int { reports.count { $0.files.contains(FileID(url)) } }

    /// Changes come in order, so once a later one is reported, all before it have been.
    func settle() async throws {
        marks += 1
        let mark = file("mark \(marks)")
        try write(mark.lastPathComponent, "")
        try await until { count(mark) > 0 }
    }

    /// What `change` leads to, up to the first report about `url`, and that nothing more comes after it.
    func once(_ url: URL, _ place: SourceLocation = #_sourceLocation, _ change: () throws -> Void) async throws {
        reports = []
        try change()
        try await until({ count(url) > 0 }, place)
        try await settle()
        #expect(count(url) == 1, sourceLocation: place)
        #expect(!reports.contains { $0.rootGone }, sourceLocation: place)
    }
}

@Test @MainActor func eachKindOfChangeIsReportedOnce() async throws {
    let watched = try await Watched()
    let note = watched.file("Note.md"), renamed = watched.file("Renamed.md")
    try await watched.once(note) { try watched.write("Note.md", "one") }
    try await watched.once(note) { try watched.write("Note.md", "two") }
    try await watched.once(note) { try FileManager.default.moveItem(at: note, to: renamed) }
    #expect(watched.count(renamed) == 1)
    try await watched.once(renamed) { try FileManager.default.removeItem(at: renamed) }
}

@Test @MainActor func aFileReplacedAsAWholeIsThereWhenReported() async throws {
    let watched = try await Watched()
    try watched.write("Note.md", "one")
    try await watched.settle()
    let note = watched.file("Note.md"), copy = watched.file("copy.tmp")
    var wasThere: Bool?
    watched.watcher = DiskWatcher(root: watched.root) { changed, _ in
        if changed.contains(where: { FileID($0) == FileID(note) }) {
            wasThere = FileManager.default.fileExists(atPath: note.path)
        }
    }
    try watched.write("copy.tmp", "two")
    #expect(rename(copy.path, note.path) == 0)
    try await until { wasThere != nil }
    #expect(wasThere == true)
}

@Test @MainActor func changesCloseTogetherAreOneReport() async throws {
    let watched = try await Watched()
    watched.reports = []
    for number in 0..<20 { try watched.write("\(number).md", "") }
    try await until { (0..<20).allSatisfy { watched.count(watched.file("\($0).md")) > 0 } }
    // A window may end in between, but not after every file.
    #expect(watched.reports.count <= 3)
}

@Test @MainActor func aSaveOfOursCanBeToldFromAnotherAppsByItsStamp() async throws {
    let watched = try await Watched()
    let note = watched.file("Note.md")
    try watched.write("Note.md", "one")
    let (buffer, loaded, _) = try DocumentFile.load(note)
    try await watched.settle()
    var saved: FileStamp?
    try await watched.once(note) { saved = try DocumentFile.save(buffer, to: note, replacing: loaded) }
    #expect(try DocumentFile.load(note).1 == saved)
    try await watched.once(note) { try watched.write("Note.md", "two") }
    #expect(try DocumentFile.load(note).1 != saved)
}

@Test @MainActor func aFolderReachedThroughALinkReportsTheRealFiles() async throws {
    let watched = try await Watched()
    let link = try watched.temporary.link("link", to: watched.root)
    watched.reports = []
    watched.watcher = DiskWatcher(root: link) { [unowned watched] changed, rootGone in
        watched.reports.append((Set(changed.map(FileID.init)), rootGone))
    }
    try watched.write("Note.md", "one")
    try await until { watched.count(watched.file("Note.md")) > 0 }
}

@Test(arguments: ["Parent/Root", "Parent"]) @MainActor
func aFolderThatIsMovedAwayAndBackIsGoneAndThenChanged(moved: String) async throws {
    let watched = try await Watched()
    let place = watched.temporary.url.appending(path: moved), away = watched.temporary.url.appending(path: "Away")
    watched.reports = []
    try FileManager.default.moveItem(at: place, to: away)
    try await until { watched.reports.last?.rootGone == true }
    try FileManager.default.moveItem(at: away, to: place)
    try await until { watched.reports.last?.rootGone == false }
    #expect(watched.reports.count { $0.rootGone } == 1)
    #expect(watched.count(watched.root) > 0)
    // It is watched as before.
    try await watched.settle()
}

@Test @MainActor func aDeletedFolderThatIsMadeAgainIsWatchedAgain() async throws {
    let watched = try await Watched()
    try FileManager.default.removeItem(at: watched.root)
    try await until { watched.reports.last?.rootGone == true }
    _ = try watched.temporary.folder("Parent/Root")
    try await until { watched.reports.last?.rootGone == false }
    try await watched.settle()
}

@Test @MainActor func aFolderThatIsNotThereIsGoneFromTheStart() async throws {
    let temporary = try TemporaryFolder()
    var gone: Bool?
    let watcher = DiskWatcher(root: temporary.url.appending(path: "none")) { gone = $1 }
    try await until { gone == true }
    withExtendedLifetime(watcher) {}
}

@Test @MainActor func nothingIsReportedOrKeptAfterTheRelease() async throws {
    final class Token {}
    let watched = try await Watched()
    weak var kept: Token?
    weak var events: FolderEvents?
    var reports = 0
    do {
        let token = Token()
        kept = token
        var first: DiskWatcher? = DiskWatcher(root: watched.root) { _, _ in withExtendedLifetime(token) { reports += 1 } }
        events = first?.events
        try watched.write("before.md", "")
        try await until { reports > 0 }
        // Changes that are still on their way.
        try watched.write("late.md", "")
        withExtendedLifetime(first) {}
        first = nil
    }
    reports = 0
    #expect(kept == nil)
    // The system's stream holds on to these until it is told to stop.
    try await until { events == nil }
    // The other watcher has seen it and more, so this one would have, too.
    try await until { watched.count(watched.file("late.md")) > 0 }
    try await watched.settle()
    #expect(reports == 0)
}

@Test @MainActor func aPlaceAboveTheFolderMeansAllOfIt() throws {
    #expect(DiskWatcher.place("/a/b/c", in: "/a/b").path == "/a/b/c")
    #expect(DiskWatcher.place("/a/b", in: "/a/b").path == "/a/b")
    #expect(DiskWatcher.place("/a", in: "/a/b").path == "/a/b")
    #expect(DiskWatcher.place("/a/bc", in: "/a/b").path == "/a/b")
    #expect(DiskWatcher.place("/a", in: "/").path == "/a")
}

// One after another: a notice reaches every watcher.
@Test(.serialized, arguments: [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification,
                  NSWorkspace.didRenameVolumeNotification]) @MainActor
func aRefusalIsKnownAndAChangeOfDisksStillBringsAFolderBack(notice: Notification.Name) async throws {
    let temporary = try TemporaryFolder()
    var gone: Bool?
    let watcher = DiskWatcher(root: temporary.url.appending(path: "Root"), start: { _ in false }) { gone = $1 }
    #expect(!watcher.isWatching)
    // The check at the start is over, so from here on only the notice can lead to a report.
    try await until { gone == true }
    let root = try temporary.folder("Root")
    NSWorkspace.shared.notificationCenter.post(name: notice, object: nil)
    try await until { gone == false }
    #expect(DiskWatcher(root: root) { _, _ in }.isWatching)
}
