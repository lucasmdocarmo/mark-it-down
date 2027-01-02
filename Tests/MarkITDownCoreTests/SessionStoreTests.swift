import Foundation
import Testing
@testable import MarkITDownCore

private func permissions(_ url: URL) -> mode_t {
    var info = stat()
    lstat(url.path, &info)
    return info.st_mode & 0o7777
}

/// A store in a folder of its own, holding `json` if there is any.
private func store(_ folder: TemporaryFolder, holding json: String? = nil) throws -> SessionStore {
    if let json { try Data(json.utf8).write(to: folder.url.appending(path: "session.json")) }
    return SessionStore(directory: folder.url)
}

private func file(_ path: String) -> String { #"{"path":"\#(path)"}"# }

private func tab(_ files: [String], front: String? = nil, id: UUID = UUID(), extra: String = "") -> String {
    let list = files.map(file).joined(separator: ",")
    return #"{"id":"\#(id)","files":[\#(list)],"front":\#(file(front ?? files[0]))\#(extra)}"#
}

@Test func aSessionComesBackAsItWasSavedAndPrivately() throws {
    let folder = try TemporaryFolder()
    let directory = folder.url.appending(path: "State")
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/a"))
    let note = FileID(URL(filePath: "/nonexistent/a/1.md"))
    session.changeStrip(w) { $0.open(note, permanent: false) }
    session.setView(ViewState(mode: .preview, anchor: 1, head: 2, topLine: 3, topOffset: 4.5, readOnly: true),
                    for: note, in: w)
    session.setExpanded(FileID(URL(filePath: "/nonexistent/a/s")), true, in: w)
    session.setLayout(w, frame: CGRect(x: 1, y: 2, width: 800, height: 600), sidebarHidden: true, sidebarWidth: 300)
    session.switchFolder(w, to: URL(filePath: "/nonexistent/b"))
    let shut = session.newWindow(folder: URL(filePath: "/nonexistent/c"))
    session.changeStrip(shut) { $0.open(FileID(URL(filePath: "/nonexistent/c/1.md")), permanent: true) }
    session.closeWindow(shut)
    session.setFavorite(URL(filePath: "/nonexistent/a"), true)
    session.preferences = Preferences()
    session.preferences.autosave = true
    session.preferences.webMedia = false
    session.preferences.markdownOpensIn = .contents
    session.preferences.listing.hidden = true

    let store = SessionStore(directory: directory)
    try store.save(session)
    try store.save(session)

    // Folders that do not exist stay.
    #expect(SessionStore(directory: directory).load() == session)
    #expect(permissions(directory) == 0o700)
    #expect(permissions(directory.appending(path: "session.json")) == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["session.json"])
    let saved = try Data(contentsOf: directory.appending(path: "session.json"))
    #expect((try JSONSerialization.jsonObject(with: saved) as? [String: Any])?["version"] as? Int == 1)
}

@Test func noSavedSessionGivesAnEmptyOne() throws {
    let folder = try TemporaryFolder()
    #expect(try store(folder).load() == AppSession())
    #expect(try folder.names.isEmpty)
}

@Test(arguments: ["{\"windows\": [", "", "[1]", #"{"version":2,"windows":[]}"#])
func aFileThatCannotBeReadAsASessionIsKeptAside(_ contents: String) throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: contents)
    #expect(store.load() == AppSession())
    #expect(try folder.names == ["session.damaged.json"])
    #expect(try Data(contentsOf: folder.url.appending(path: "session.damaged.json")) == Data(contents.utf8))
}

@Test func aFileThatCannotBeReadIsLeftWhereItIsAndNotOverwritten() throws {
    let folder = try TemporaryFolder()
    let json = #"{"preferences":{"autosave":true}}"#
    let store = try store(folder, holding: json)
    let saved = folder.url.appending(path: "session.json")
    try #require(chmod(saved.path, 0) == 0)
    #expect(store.load() == AppSession())
    #expect(throws: (any Error).self) { try store.save(AppSession()) }
    #expect(try folder.names == ["session.json"])
    try #require(chmod(saved.path, 0o600) == 0)
    #expect(try Data(contentsOf: saved) == Data(json.utf8))
    #expect(store.load().preferences.autosave)
}

@Test func missingSettingsGetTheirDefaults() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: #"""
    {"preferences":{"autosave":true,"listing":{"hidden":true}},
     "windows":[{"current":{"path":"/n/a"},
                 "workspaces":[{"folder":{"path":"/n/a"},"strip":{"items":[\#(tab(["/n/a/1.md"]))]},
                                "views":[{"file":{"path":"/n/a/1.md"},"head":7}]}]}]}
    """#)
    let session = store.load()
    #expect(session.preferences.autosave)
    #expect(session.preferences.webMedia)
    #expect(session.preferences.markdownOpensIn == .preview)
    #expect(session.preferences.otherOpensIn == .contents)
    #expect(session.preferences.listing == ListingOptions(allFiles: false, hidden: true))
    let window = try #require(session.windows.first)
    #expect(window.sidebarWidth == 240)
    #expect(window.sidebarHidden == nil)
    #expect(window.frame == .zero)
    #expect(window.history.isEmpty)
    let view = window.workspaces[window.current]?.views.values.first
    #expect(view == ViewState(mode: .contents, anchor: 0, head: 7, topLine: 0, topOffset: 0, readOnly: false))
    #expect(try folder.names == ["session.json"])
}

@Test func aBadWindowOrWorkspaceIsDroppedAlone() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: #"""
    {"windows":[5,{"sidebarWidth":200},
                {"current":{"path":"/n/a"},"history":[{"path":"/n/b"},7,{"path":"/n/a"}],
                 "workspaces":[{"strip":{}},{"folder":{"path":"/n/b"},"strip":"nonsense"}]}],
     "closed":[null,{"folder":{"path":"/n/c"},"strip":{"items":[\#(tab(["/n/c/1.md"]))]}},
               {"folder":{"path":"/n/c"},"strip":{"items":[\#(tab(["/n/c/2.md"]))]}},
               {"folder":{"path":"/n/empty"}}],
     "favorites":[{"path":"/n/a"},{},{"path":"/n/a"}],"recents":"nonsense"}
    """#)
    let session = store.load()
    #expect(session.windows.count == 1)
    let window = try #require(session.windows.first)
    // The shown folder always has a workspace.
    #expect(Set(window.workspaces.keys.map(\.path)) == ["/n/a", "/n/b"])
    #expect(window.history.map(\.path) == ["/n/b"])
    #expect(session.closed.map(\.folder.path) == ["/n/c"])
    #expect(session.closed.first?.strip.activeFile?.path == "/n/c/1.md")
    #expect(session.favorites.map(\.path) == ["/n/a"])
    #expect(session.recents.isEmpty)
}

@Test func aBrokenStripIsRepaired() throws {
    let folder = try TemporaryFolder()
    let temporary = UUID(), pinned = UUID(), pile = UUID(), twin = UUID()
    let items = [
        tab(["/n/1"], id: temporary, extra: #","isTemporary":true,"pileName":"lonely""#),
        tab(["/n/2"], id: twin, extra: #","isTemporary":true"#),
        tab(["/n/3"], id: pinned, extra: #","isPinned":true,"isTemporary":true"#),
        tab(["/n/4", "/n/1", "/n/5", "/n/4"], front: "/n/9", id: pile, extra: #","isTemporary":true,"pileName":"p""#),
        tab(["/n/6"], id: twin),
        #"{"files":[],"front":{"path":"/n/7"}}"#,
        #"{"files":[{"path":"/n/1"}]}"#,
        "3",
    ]
    let strip = """
    {"items":[\(items.joined(separator: ","))],"active":"\(UUID())",
     "recent":[\(["/n/5", "/n/8", "/n/5", "/n/2"].map(file).joined(separator: ","))]}
    """
    let store = try store(folder, holding:
        #"{"windows":[{"current":{"path":"/n"},"workspaces":[{"folder":{"path":"/n"},"strip":\#(strip)}]}]}"#)
    let window = try #require(store.load().windows.first)
    let fixed = try #require(window.workspaces[window.current]?.strip)

    #expect(fixed.items.map { $0.files.map(\.path) }
        == [["/n/3"], ["/n/1"], ["/n/2"], ["/n/4", "/n/5"], ["/n/6"]])
    #expect(fixed.items.map(\.isPinned) == [true, false, false, false, false])
    #expect(fixed.items.map(\.isTemporary) == [false, true, false, false, false])
    #expect(fixed.items.map(\.pileName) == [nil, nil, nil, "p", nil])
    #expect(fixed.items[3].front.path == "/n/4")
    #expect(Set(fixed.items.map(\.id)).count == 5)
    // The missing active item becomes the one with the file used last.
    #expect(fixed.active == fixed.items[3].id)
    #expect(fixed.recent.map(\.path) == ["/n/4", "/n/5", "/n/2", "/n/3", "/n/1", "/n/6"])
}

@Test func aSavedSessionDoesNotKeepOneFileInTwoWindows() throws {
    let folder = try TemporaryFolder()
    let strip = #"{"items":[\#(tab(["/n/1"]))]}"#
    let window = #"{"current":{"path":"/n"},"workspaces":[{"folder":{"path":"/n"},"strip":\#(strip)}]}"#
    let session = try store(folder, holding: #"{"windows":[\#(window),\#(window)]}"#).load()
    #expect(session.windows.map { session.openFiles(in: $0.id).count } == [1, 0])
    #expect(session.windows[0].id != session.windows[1].id)
}

// MARK: - Fix round 1

@Test(arguments: [
    #"{"version":"x","preferences":{"autosave":true}}"#,
    #"{"version":1.5,"preferences":{"autosave":true}}"#,
    #"{"preferences":{"autosave":true},"windows":5}"#,
    #"{"preferences":{"autosave":true},"windows":[{"sidebarWidth":200}]}"#,
    #"{"preferences":{"autosave":true},"closed":[{"folder":7}]}"#,
    #"{"preferences":{"autosave":true},"favorites":[{"path":"relative"}]}"#,
    #"{"preferences":{"autosave":true,"markdownOpensIn":"something new"}}"#,
    #"{"preferences":{"autosave":true,"webMedia":"yes"}}"#,
    #"{"preferences":{"autosave":true},"closed":[{"folder":{"path":"/n"},"expanded":[3]}]}"#,
])
func aCopyIsKeptOfAFileThatIsOnlyPartlyUnderstood(_ contents: String) throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: contents)
    #expect(store.load().preferences.autosave)
    #expect(try folder.names == ["session.damaged.json", "session.json"])
    let copy = folder.url.appending(path: "session.damaged.json")
    #expect(try Data(contentsOf: copy) == Data(contents.utf8))
    #expect(permissions(copy) == 0o600)
}

@Test func copiesDoNotReplaceEachOtherUntilAllNamesAreTaken() throws {
    let folder = try TemporaryFolder()
    let names = ["session.damaged.json"] + (2...5).map { "session.damaged-\($0).json" }
    try FileManager.default.createDirectory(at: folder.url.appending(path: names[1]),
                                            withIntermediateDirectories: false)
    for n in 1...5 {
        let store = try store(folder, holding: "bad \(n)")
        try #require(chmod(folder.url.appending(path: "session.json").path, 0o644) == 0)
        #expect(store.load() == AppSession())
    }
    func text(_ name: String) throws -> String {
        String(decoding: try Data(contentsOf: folder.url.appending(path: name)), as: UTF8.self)
    }
    // The folder is in the way of the second name; the last one took the fifth text.
    #expect(try [names[0], names[2], names[3], names[4]].map(text) == ["bad 1", "bad 2", "bad 3", "bad 5"])
    #expect(permissions(folder.url.appending(path: names[0])) == 0o600)
    #expect(try folder.names == names.sorted())
}

@Test func theSameFileIsCopiedOnce() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: #"{"windows":5}"#)
    _ = store.load()
    _ = store.load()
    try store.save(AppSession())
    #expect(try folder.names == ["session.damaged.json", "session.json"])
}

@Test(arguments: ["not a session", #"{"windows":5}"#, #"{"version":2}"#])
func aFileThatCouldNotBeCopiedIsNotSavedOver(_ contents: String) throws {
    let folder = try TemporaryFolder()
    let names = ["session.damaged.json"] + (2...5).map { "session.damaged-\($0).json" }
    for name in names {
        try FileManager.default.createDirectory(at: folder.url.appending(path: name),
                                                withIntermediateDirectories: false)
    }
    let store = try store(folder, holding: contents)
    let saved = folder.url.appending(path: "session.json")
    _ = store.load()
    #expect(throws: (any Error).self) { try store.save(AppSession()) }
    #expect(try Data(contentsOf: saved) == Data(contents.utf8))
    // Another store knows as much: the file itself tells.
    #expect(throws: (any Error).self) { try SessionStore(directory: folder.url).save(AppSession()) }

    try FileManager.default.removeItem(at: folder.url.appending(path: names[2]))
    try store.save(AppSession())
    #expect(try Data(contentsOf: folder.url.appending(path: names[2])) == Data(contents.utf8))
    #expect(store.load() == AppSession())
}

@Test func aWindowWithoutAShownFolderTakesAnotherOfItsFolders() throws {
    let folder = try TemporaryFolder()
    func workspace(_ path: String) -> String { #"{"folder":{"path":"\#(path)"}}"# }
    let all = [workspace("/n/b"), workspace("/n/c"), workspace("/n/a")].joined(separator: ",")
    let store = try store(folder, holding: #"""
    {"windows":[{"history":[{"path":"/n/a"},{"path":"/n/c"},{"path":"/n/gone"}],"workspaces":[\#(all)]},
                {"current":7,"workspaces":[\#(all)]},
                {"history":[{"path":"/n/a"}]}]}
    """#)
    let session = store.load()
    #expect(session.windows.map(\.current.path) == ["/n/c", "/n/a"])
}

@Test func theLimitsHoldForASavedSessionToo() throws {
    let folder = try TemporaryFolder()
    let recents = (0..<30).map { file("/n/\($0)") }.joined(separator: ",")
    let closed = (0..<130).map { #"{"folder":\#(file("/n/\($0)")),"strip":{"items":[\#(tab(["/n/\($0)/x"]))]}}"# }
    let session = try store(folder, holding:
        #"{"recents":[\#(recents)],"closed":[\#(closed.joined(separator: ","))]}"#).load()
    #expect(session.recents.count == 20)
    #expect(session.recents.first?.path == "/n/0")
    #expect(session.closed.count == 100)
    #expect(session.closed.last?.folder.path == "/n/99")
}

@Test func savedViewsAreOfOpenFilesAndValuesThatMakeSense() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: #"""
    {"windows":[{"current":{"path":"/n/"},"frame":[[5,5],[-100,300]],
                 "workspaces":[{"folder":{"path":"/n"},"strip":{"items":[\#(tab(["/n/1"]))]},
                                "expanded":["/n/s/"],
                                "views":[{"file":{"path":"/n/1"},"anchor":-1,"head":-2,"topLine":-3,"topOffset":-4.5},
                                         {"file":{"path":"/n/closed"},"head":1}]}]},
                {"current":{"path":"/m"},"frame":[[5,5],[100,0]]}]}
    """#)
    let window = try #require(store.load().windows.first)
    let workspace = try #require(window.workspaces[window.current])
    #expect(window.current.path == "/n")
    #expect(window.frame == .zero)
    #expect(store.load().windows.last?.frame == .zero)
    #expect(workspace.expanded == ["/n/s"])
    #expect(workspace.views.map(\.key.path) == ["/n/1"])
    #expect(workspace.views.values.first == ViewState())
}

@Test func aFolderThatIsNoFileIsSavedWithoutLoss() throws {
    let folder = try TemporaryFolder()
    var session = AppSession()
    _ = session.newWindow(folder: try #require(URL(string: "https://example.com/x/")))
    let store = try store(folder)
    try store.save(session)
    #expect(store.load() == session)
    #expect(try folder.names == ["session.json"])
}

@Test func aRememberedFolderKeepsViewsOfItsOwnFilesOnly() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: #"""
    {"closed":[{"folder":{"path":"/n"},"strip":{"items":[\#(tab(["/n/1"]))]},
                "views":[{"file":{"path":"/n/1"}},{"file":{"path":"/n/gone"}}]}]}
    """#)
    #expect(store.load().closed.first?.views.map(\.key.path) == ["/n/1"])
}

@Test func aFileUnreadAtLoadIsCopiedBeforeItIsSavedOver() throws {
    let folder = try TemporaryFolder()
    let json = #"{"preferences":{"autosave":true}}"#
    let store = try store(folder, holding: json)
    let saved = folder.url.appending(path: "session.json")
    defer { chmod(saved.path, 0o600) }
    try #require(chmod(saved.path, 0) == 0)
    #expect(store.load() == AppSession())
    try #require(chmod(saved.path, 0o600) == 0)

    // A copy of the store remembers too.
    let other = store
    var session = AppSession()
    session.preferences.webMedia = false
    try other.save(session)
    let copy = folder.url.appending(path: "session.damaged.json")
    #expect(try Data(contentsOf: copy) == Data(json.utf8))
    #expect(permissions(copy) == 0o600)
    #expect(SessionStore(directory: folder.url).load() == session)

    session.preferences.autosave = true
    try store.save(session)
    #expect(try folder.names == ["session.damaged.json", "session.json"])
}

@Test func aFileUnreadAtLoadIsNotSavedOverWithoutItsCopy() throws {
    let folder = try TemporaryFolder()
    let names = ["session.damaged.json"] + (2...5).map { "session.damaged-\($0).json" }
    for name in names {
        try FileManager.default.createDirectory(at: folder.url.appending(path: name),
                                                withIntermediateDirectories: false)
    }
    let json = #"{"preferences":{"autosave":true}}"#
    let store = try store(folder, holding: json)
    let saved = folder.url.appending(path: "session.json")
    defer { chmod(saved.path, 0o600) }
    try #require(chmod(saved.path, 0) == 0)
    _ = store.load()
    try #require(chmod(saved.path, 0o600) == 0)
    #expect(throws: (any Error).self) { try store.save(AppSession()) }
    #expect(throws: (any Error).self) { try store.save(AppSession()) }
    #expect(try Data(contentsOf: saved) == Data(json.utf8))
}

// MARK: - Fix round 2

private func changed(_ autosave: Bool) -> AppSession {
    var session = AppSession()
    session.preferences.autosave = autosave
    session.preferences.webMedia = false
    return session
}

private let readable = #"{"preferences":{"autosave":true}}"#

/// The folder's names after a save that had to keep `expected` aside.
private func expectCopy(of expected: String, in folder: TemporaryFolder) throws {
    #expect(try folder.names == ["session.damaged.json", "session.json"])
    #expect(try Data(contentsOf: folder.url.appending(path: "session.damaged.json")) == Data(expected.utf8))
}

/// The copy shares what the store knows, so the file it loaded whole counts as known.
@Test func aWholeLoadByACopyOfTheStoreCountsForTheStore() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: readable)
    let saved = folder.url.appending(path: "session.json")
    defer { chmod(saved.path, 0o600) }
    try #require(chmod(saved.path, 0) == 0)
    _ = store.load()
    try #require(chmod(saved.path, 0o600) == 0)
    let copy = store
    #expect(copy.load().preferences.autosave)
    try store.save(changed(false))
    #expect(try folder.names == ["session.json"])
}

@Test func aSeparateStoreThatHasSeenNothingKeepsACopy() throws {
    let folder = try TemporaryFolder()
    let first = try store(folder, holding: readable)
    _ = first.load()
    try SessionStore(directory: folder.url).save(changed(false))
    try expectCopy(of: readable, in: folder)
}

@Test func aFileReplacedSinceTheLoadIsCopied() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder, holding: readable)
    _ = store.load()
    let other = #"{"preferences":{"webMedia":false}}"#
    _ = try MarkITDownCoreTests.store(folder, holding: other)
    try store.save(changed(true))
    try expectCopy(of: other, in: folder)
}

@Test func aFileThatAppearedAfterTheLoadIsCopied() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder)
    _ = store.load()
    _ = try MarkITDownCoreTests.store(folder, holding: readable)
    try store.save(changed(false))
    try expectCopy(of: readable, in: folder)
}

@Test func aSaveWithoutAnyLoadKeepsACopy() throws {
    let folder = try TemporaryFolder()
    try store(folder, holding: readable).save(changed(false))
    try expectCopy(of: readable, in: folder)
}

@Test func ordinaryUseMakesNoCopy() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder)
    _ = store.load()
    for autosave in [false, true, false] { try store.save(changed(autosave)) }
    _ = store.load()
    try store.save(changed(true))
    let next = SessionStore(directory: folder.url)
    #expect(next.load() == changed(true))
    try next.save(changed(false))
    #expect(try folder.names == ["session.json"])
}

private func inode(_ url: URL) -> UInt64 {
    var info = stat()
    lstat(url.path, &info)
    return info.st_ino
}

@Test func anUnchangedSessionIsNotWrittenAgain() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder)
    let saved = folder.url.appending(path: "session.json")
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/a"))
    for n in 0..<30 {
        let note = FileID(URL(filePath: "/nonexistent/a/\(n)"))
        session.changeStrip(w) { $0.open(note, permanent: true) }
        session.setView(ViewState(head: n), for: note, in: w)
        session.setExpanded(note, true, in: w)
    }
    try store.save(session)
    let first = inode(saved)
    try store.save(session)
    #expect(inode(saved) == first)
    // Nor after a restart: loading and saving gives the same bytes.
    let next = SessionStore(directory: folder.url)
    try next.save(next.load())
    #expect(inode(saved) == first)
    // A file that changed under the store is written over, after its copy.
    try Data(readable.utf8).write(to: saved)
    try store.save(session)
    #expect(store.load() == session)
    #expect(try folder.names == ["session.damaged.json", "session.json"])
}

@Test func whatHasNoOrderOfItsOwnIsSavedSorted() throws {
    let folder = try TemporaryFolder()
    let store = try store(folder)
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/a"))
    let notes = (10..<60).map { FileID(URL(filePath: "/nonexistent/a/\($0)")) }
    for note in notes {
        session.changeStrip(w) { $0.open(note, permanent: true) }
        session.setView(ViewState(), for: note, in: w)
        session.setExpanded(note, true, in: w)
    }
    try store.save(session)
    let data = try Data(contentsOf: folder.url.appending(path: "session.json"))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let window = try #require((object["windows"] as? [[String: Any]])?.first)
    let workspace = try #require((window["workspaces"] as? [[String: Any]])?.first)
    #expect(workspace["expanded"] as? [String] == notes.map(\.path))
    let views = try #require(workspace["views"] as? [[String: Any]])
    #expect(views.compactMap { ($0["file"] as? [String: String])?["path"] } == notes.map(\.path))
    // Keys too.
    #expect(String(decoding: data, as: UTF8.self).hasPrefix(#"{"closed":"#))
}

@Test func aLoadAndASaveStartedTogetherLeaveTheSavedFile() throws {
    let folder = try TemporaryFolder()
    let saved = folder.url.appending(path: "session.json")
    var lost = 0
    for n in 0..<300 {
        let store = try store(folder, holding: "damaged \(n)")
        DispatchQueue.concurrentPerform(iterations: 2) { side in
            if side == 0 { _ = store.load() } else { try? store.save(AppSession()) }
        }
        if !FileManager.default.fileExists(atPath: saved.path) { lost += 1 }
    }
    #expect(lost == 0)
}

@Test func panesComeBackInOrderAndEachOnce() throws {
    let folder = try TemporaryFolder(), store = try store(folder)
    var session = AppSession()
    let ids = (0..<4).map { _ in session.newWindow(folder: URL(filePath: "/nonexistent/a")) }
    session.setPanes(ids[0], [ids[2], ids[1]])
    try store.save(session)
    #expect(store.load() == session)
    #expect(store.load().windows.first { $0.id == ids[0] }?.panes == [ids[2], ids[1]])

    // What a damaged file could ask for: a pane twice, one that has panes itself, one that is not there.
    session.setPanes(ids[3], [ids[2], ids[0], ids[3], UUID()])
    let all = session.windows.flatMap(\.panes)
    #expect(Set(all) == [ids[1], ids[2]] && all.count == 2)
    session.closeWindow(ids[1])
    #expect(!session.windows.flatMap(\.panes).contains(ids[1]))
}

@Test func namesOfSavedFoldersComeBackAndASessionWithoutThemHasNoTrace() throws {
    let folder = try TemporaryFolder(), store = try store(folder)
    let saved = folder.url.appending(path: "session.json"), a = URL(filePath: "/nonexistent/a")
    var session = AppSession()
    _ = session.newWindow(folder: a)
    session.setFavorite(a, true)
    try store.save(session)
    func keys() throws -> Set<String> {
        Set(try #require(JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as? [String: Any]).keys)
    }
    // As it was before there were names, so an older version finds what it knows.
    #expect(try keys() == ["version", "windows", "favorites", "recents", "closed", "preferences"])
    session.setFolderName(FileID(a), "Thesis")
    try store.save(session)
    #expect(try keys().contains("folderNames"))
    #expect(SessionStore(directory: folder.url).load() == session)
    #expect(try folder.names == ["session.json"])
}

@Test func aSessionFromBeforeFoldersPerPaneOpensWhole() throws {
    let first = UUID(), second = UUID(), folder = try TemporaryFolder()
    func window(_ id: UUID, _ name: String, _ panes: String) -> String {
        #"{"id":"\#(id)","current":\#(file("/nonexistent/a")),"history":[],"frame":[[1,2],[800,600]],"sidebarWidth":240,"#
            + #""workspaces":[{"folder":\#(file("/nonexistent/a")),"strip":{"items":[\#(tab(["/nonexistent/a/\(name)"]))]},"views":[],"expanded":[]}]\#(panes)}"#
    }
    let store = try store(folder, holding: #"{"version":1,"favorites":[\#(file("/nonexistent/a"))],"recents":[],"closed":[],"windows":["#
        + window(first, "1.md", #","panes":["\#(second)"]"#) + "," + window(second, "2.md", "") + "]}")
    var session = store.load()
    #expect(session.windows.map(\.id) == [first, second] && session.windows[0].panes == [second])
    #expect(session.openFiles(in: second) == [FileID(URL(filePath: "/nonexistent/a/2.md"))])
    #expect(session.favorites.count == 1 && session.folderNames.isEmpty)
    session.switchFolder(second, to: URL(filePath: "/nonexistent/b"))
    try store.save(session)
    #expect(store.load() == session)
}

@Test func aDamagedNameIsDroppedAloneAndACopyKept() throws {
    let folder = try TemporaryFolder()
    let contents = #"{"favorites":[\#(file("/nonexistent/a"))],"folderNames":[{"folder":"/nonexistent/a","name":5}]}"#
    let session = try store(folder, holding: contents).load()
    #expect(session.favorites.count == 1 && session.folderNames.isEmpty)
    #expect(try folder.names == ["session.damaged.json", "session.json"])
}

@Test func texSettingsSurviveARestart() throws {
    let folder = try TemporaryFolder(), store = try store(folder)
    let main = FileID(URL(filePath: "/nonexistent/a/main.tex")), part = FileID(URL(filePath: "/nonexistent/a/part.tex"))
    var session = AppSession()
    _ = session.newWindow(folder: URL(filePath: "/nonexistent/a"))
    session.texProjects[main] = TeXSettings(engine: .lualatex, trigger: .byHand, levelsAbove: 2, allowsManyFiles: true)
    session.texMains[part] = main
    session.preferences.texOpensIn = .contents
    session.setView(ViewState(mode: .side), for: part, in: session.windows[0].id)
    try store.save(session)
    #expect(store.load() == session)
    #expect(try folder.names == ["session.json"])

    // A renamed folder takes them along.
    session.rename(FileID(URL(filePath: "/nonexistent/a")), to: FileID(URL(filePath: "/nonexistent/b")))
    let moved = FileID(URL(filePath: "/nonexistent/b/main.tex"))
    #expect(session.texProjects[moved]?.engine == .lualatex)
    #expect(session.texMains == [FileID(URL(filePath: "/nonexistent/b/part.tex")): moved])
}

@Test func aDamagedTexSettingCostsOnlyItself() throws {
    let folder = try TemporaryFolder()
    let contents = #"{"texProjects":[{"main":"/nonexistent/a.tex","settings":{"engine":"troff","levelsAbove":-3,"#
        + #""trigger":"onSave"}},{"main":5},{"main":"/nonexistent/b.tex","settings":{}}],"#
        + #""texMains":[{"file":"/nonexistent/c.tex"},{"file":"/nonexistent/d.tex","main":"/nonexistent/b.tex"}]}"#
    let session = try store(folder, holding: contents).load()
    #expect(session.texProjects == [FileID(URL(filePath: "/nonexistent/a.tex")): TeXSettings(trigger: .onSave),
                                    FileID(URL(filePath: "/nonexistent/b.tex")): TeXSettings()])
    #expect(session.texMains == [FileID(URL(filePath: "/nonexistent/d.tex")): FileID(URL(filePath: "/nonexistent/b.tex"))])
    #expect(try folder.names == ["session.damaged.json", "session.json"])
}

@Test func anOlderSessionOpens() throws {
    let folder = try TemporaryFolder()
    let session = try store(folder, holding: #"{"version":1,"preferences":{"autosave":true}}"#).load()
    #expect(session.texProjects.isEmpty && session.texMains.isEmpty)
    #expect(session.preferences.autosave && session.preferences.texOpensIn == .side)
    #expect(try folder.names == ["session.json"])
    // With nothing chosen the new lists are not written, as an older version knows them.
    let saved = SessionStore(directory: folder.url)
    try saved.save(session)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.url.appending(path: "session.json")))
    let keys = Set(try #require(object as? [String: Any]).keys)
    #expect(keys.isDisjoint(with: ["texProjects", "texMains"]))
}

@Test func keepsTheDividerOfTheTextAndThePDF() throws {
    let folder = try TemporaryFolder()
    let saved = SessionStore(directory: folder.url)
    var session = AppSession()
    #expect(session.texDivider == 0.5)
    session.texDivider = 0.625
    try saved.save(session)
    #expect(saved.load().texDivider == 0.625)
    // One from another hand does not leave a side with no width.
    #expect(try store(folder, holding: #"{"version":1,"texDivider":7}"#).load().texDivider == 0.9)
}
