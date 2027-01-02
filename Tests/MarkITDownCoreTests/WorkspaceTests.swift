import Foundation
import Testing
@testable import MarkITDownCore

// Folders that do not exist: the session works on IDs alone.
private let a = URL(filePath: "/nonexistent/a"), b = URL(filePath: "/nonexistent/b")
private let c = URL(filePath: "/nonexistent/c")

private func id(_ path: String) -> FileID { FileID(URL(filePath: "/nonexistent/" + path)) }

private extension AppSession {
    mutating func open(_ path: String, in window: UUID) {
        changeStrip(window) { $0.open(id(path), permanent: true) }
    }

    func window(_ window: UUID) -> WindowState { windows.first { $0.id == window }! }
    func shown(_ window: UUID) -> Workspace { let w = self.window(window); return w.workspaces[w.current]! }
    func files(_ window: UUID) -> [FileID] { shown(window).strip.items.flatMap(\.files) }
}

private let reading = ViewState(mode: .preview, anchor: 3, head: 9, topLine: 40, topOffset: 2.5, readOnly: true)

// MARK: - Switching folders

@Test func flippingBackRestoresTabsPilesTheActiveFileAndViews() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    for file in ["a/1.md", "a/2.md", "a/3.md"] { session.open(file, in: w) }
    session.changeStrip(w) { strip in
        strip.pile(item: strip.items[0].id, onto: strip.items[1].id)
        strip.select(file: id("a/2.md"))
    }
    session.setView(reading, for: id("a/2.md"), in: w)
    session.setExpanded(id("a/sub"), true, in: w)
    let before = session.shown(w)

    session.switchFolder(w, to: b)
    #expect(session.files(w).isEmpty)
    session.open("b/1.md", in: w)
    let other = session.shown(w)
    session.switchFolder(w, to: a)

    #expect(session.shown(w) == before)
    #expect(before.strip.activeFile == id("a/2.md"))
    #expect(before.strip.items.contains { $0.isPile })
    #expect(before.views == [id("a/2.md"): reading])
    #expect(before.expanded == [id("a/sub").path])
    session.flipBack(w)
    #expect(session.shown(w) == other)
    session.flipBack(w)
    #expect(session.shown(w) == before)
}

@Test func flippingGoesBetweenTheLastTwoFolders() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.flipBack(w)
    #expect(session.window(w).current == FileID(a))
    session.switchFolder(w, to: b)
    session.switchFolder(w, to: c)
    session.switchFolder(w, to: c)
    var seen: [FileID] = []
    for _ in 0..<3 {
        session.flipBack(w)
        seen.append(session.window(w).current)
    }
    #expect(seen == [FileID(b), FileID(c), FileID(b)])
    #expect(session.window(w).history == [FileID(a), FileID(c)])
}

// MARK: - Windows and closed folders

@Test func aSecondWindowStartsEmptyAndAClosedOneComesBack() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/1.md", in: first)
    session.setView(reading, for: id("a/1.md"), in: first)
    let second = session.newWindow(folder: a)
    #expect(session.files(second).isEmpty)

    let kept = session.shown(first)
    session.closeWindow(first)
    #expect(session.closed == [kept])
    // The window that already shows the folder keeps its own tabs; the closed set waits.
    session.switchFolder(second, to: b)
    session.switchFolder(second, to: a)
    #expect(session.files(second).isEmpty)
    #expect(session.closed == [kept])
    // Closing it keeps nothing, so the earlier set survives.
    session.closeWindow(second)
    #expect(session.windows.isEmpty)
    #expect(session.closed == [kept])

    let third = session.newWindow(folder: a)
    #expect(session.shown(third) == kept)
    #expect(session.closed.isEmpty)
}

@Test func switchingToAClosedFolderRestoresItOnlyWhenNoWindowHasIt() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/1.md", in: first)
    session.closeWindow(first)
    let second = session.newWindow(folder: b)
    session.switchFolder(second, to: a)
    #expect(session.files(second) == [id("a/1.md")])
    #expect(session.closed.isEmpty)
}

@Test func closingAWindowKeepsItsFoldersNewestFirstWithTheShownOneNewest() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.open("a/1.md", in: w)
    session.switchFolder(w, to: b)
    session.open("b/1.md", in: w)
    session.switchFolder(w, to: c)
    session.open("c/1.md", in: w)
    session.switchFolder(w, to: a)
    session.closeWindow(UUID())
    #expect(session.windows.count == 1)
    session.closeWindow(w)
    #expect(session.closed.map(\.folder) == [FileID(a), FileID(c), FileID(b)])
}

@Test func closedHoldsOneSetPerFolderAndAtMostAHundred() {
    var session = AppSession()
    for n in 0..<105 {
        let w = session.newWindow(folder: URL(filePath: "/nonexistent/\(n)"))
        session.open("\(n)/x.md", in: w)
        session.closeWindow(w)
    }
    #expect(session.closed.count == 100)
    #expect(session.closed.first?.folder == id("104"))
    #expect(session.closed.last?.folder == id("5"))

    // Two windows on one folder: the one closed later replaces the set.
    let one = session.newWindow(folder: a), two = session.newWindow(folder: a)
    session.open("a/1.md", in: one)
    session.open("a/2.md", in: two)
    session.closeWindow(one)
    session.closeWindow(two)
    #expect(session.closed.filter { $0.folder == FileID(a) }.map { $0.strip.activeFile } == [id("a/2.md")])
}

@Test func aFileOpenInAnotherWindowIsLeftOutOfARestoredSet() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("shared.md", in: first)
    session.open("a/1.md", in: first)
    session.setView(reading, for: id("shared.md"), in: first)
    session.closeWindow(first)

    let other = session.newWindow(folder: b)
    session.open("shared.md", in: other)
    let again = session.newWindow(folder: a)
    #expect(session.files(again) == [id("a/1.md")])
    #expect(session.shown(again).views.isEmpty)
}

@Test func aFileLivesInOneWindowButMayBeInSeveralOfItsFolders() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("x.md", in: first)
    session.switchFolder(first, to: b)
    session.open("x.md", in: first)
    #expect(session.files(first) == [id("x.md")])
    let second = session.newWindow(folder: c)
    session.open("x.md", in: second)
    #expect(session.files(second).isEmpty)
    #expect(session.openFiles(in: first) == [id("x.md")])
    #expect(session.openFiles(in: second).isEmpty)
    #expect(session.openFiles(in: UUID()).isEmpty)
    // The shown folder is preferred.
    let found = session.locate(id("x.md"))
    #expect(found?.window == first && found?.folder == FileID(b))
    #expect(session.locate(id("y.md")) == nil)
}

// MARK: - Which window

@Test func theClosestContainingFolderWins() {
    var session = AppSession()
    let outer = session.newWindow(folder: a)
    let inner = session.newWindow(folder: URL(filePath: "/nonexistent/a/b"))
    #expect(session.windowFor(id("a/b/c.md")) == inner)
    #expect(session.windowFor(id("a/c.md")) == outer)
    #expect(session.windowFor(id("ab/c.md")) == nil)
    #expect(session.windowFor(id("a")) == nil)
    // Only the folder a window shows counts.
    session.switchFolder(inner, to: c)
    #expect(session.windowFor(id("a/b/c.md")) == outer)
}

@Test func onATieTheWindowUsedLastWins() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    let second = session.newWindow(folder: a)
    #expect(session.windows.map(\.id) == [second, first])
    #expect(session.windowFor(id("a/1.md")) == second)
    session.use(first)
    session.use(UUID())
    #expect(session.windows.map(\.id) == [first, second])
    #expect(session.windowFor(id("a/1.md")) == first)
}

@Test func theRootContainsEverything() {
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/"))
    #expect(session.windowFor(id("a/1.md")) == w)
}

// MARK: - Lists and views

@Test func recentsKeepTwentyNewestFirstEachOnce() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    for n in 0..<25 { session.switchFolder(w, to: URL(filePath: "/nonexistent/\(n)")) }
    session.switchFolder(w, to: URL(filePath: "/nonexistent/10"))
    #expect(session.recents.count == 20)
    #expect(Array(session.recents.prefix(3)) == [id("10"), id("24"), id("23")])
    #expect(Set(session.recents).count == 20)
}

@Test func favoritesHoldEachFolderOnce() {
    var session = AppSession()
    session.setFavorite(a, true)
    session.setFavorite(b, true)
    session.setFavorite(a, true)
    #expect(session.favorites == [FileID(a), FileID(b)])
    session.setFavorite(a, false)
    #expect(session.favorites == [FileID(b)])
}

@Test func viewsAreKeptOnlyForOpenFiles() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.setView(reading, for: id("a/1.md"), in: w)
    #expect(session.shown(w).views.isEmpty)
    session.open("a/1.md", in: w)
    session.setView(reading, for: id("a/1.md"), in: w)
    session.changeStrip(w) { $0.close(file: id("a/1.md")) }
    #expect(session.shown(w).views.isEmpty)
}

@Test func expandedFoldersClose() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.setExpanded(id("a/sub"), true, in: w)
    session.setExpanded(id("a/sub"), false, in: w)
    #expect(session.shown(w).expanded.isEmpty)
}

@Test func numbersThatCannotBeSavedAreNotKept() throws {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.open("a/1.md", in: w)
    var view = reading
    view.topOffset = .nan
    session.setView(view, for: id("a/1.md"), in: w)
    session.setLayout(w, frame: CGRect(x: Double.infinity, y: 0, width: 1, height: 1), sidebarHidden: true,
                      sidebarWidth: .nan)
    #expect(session.shown(w).views[id("a/1.md")]?.topOffset == 0)
    #expect(session.window(w).frame == .zero)
    #expect(session.window(w).sidebarWidth == 240)
    session.setLayout(w, frame: CGRect(x: 1, y: 2, width: 500, height: 400), sidebarHidden: nil, sidebarWidth: 900)
    #expect(session.window(w).frame == CGRect(x: 1, y: 2, width: 500, height: 400))
    #expect(session.window(w).sidebarWidth == 400)
    _ = try JSONEncoder().encode(session)
}

@Test func aViewIsPlainJSONWithTheNamesTheEditorUses() throws {
    let data = try JSONEncoder().encode(reading)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object.keys.sorted() == ["anchor", "head", "mode", "readOnly", "topLine", "topOffset"])
    #expect(object["mode"] as? String == "preview")
}

// MARK: - Renaming

@Test func renamingAFolderUpdatesEveryPlaceThatHoldsIt() {
    var session = AppSession()
    let old = URL(filePath: "/nonexistent/a/old")
    let shut = session.newWindow(folder: URL(filePath: "/nonexistent/a/old/closed"))
    session.open("a/old/closed/z.md", in: shut)
    session.closeWindow(shut)

    let w = session.newWindow(folder: old)
    session.open("a/old/1.md", in: w)
    session.open("a/old/sub/2.md", in: w)
    session.open("a/older.md", in: w)
    session.setView(reading, for: id("a/old/1.md"), in: w)
    session.setExpanded(id("a/old/sub"), true, in: w)
    session.setFavorite(old, true)
    session.switchFolder(w, to: a)
    session.open("a/old/1.md", in: w)
    session.setExpanded(id("a/old"), true, in: w)
    session.flipBack(w)
    session.switchFolder(w, to: URL(filePath: "/nonexistent/a/old/sub"))

    session.rename(id("a/old"), to: id("a/new"))

    let window = session.window(w)
    #expect(window.current == id("a/new/sub"))
    #expect(window.history == [id("a"), id("a/new")])
    #expect(Set(window.workspaces.keys) == [id("a"), id("a/new"), id("a/new/sub")])
    #expect(window.workspaces.allSatisfy { $0.key == $0.value.folder })
    let moved = window.workspaces[id("a/new")]!
    #expect(moved.strip.items.flatMap(\.files) == [id("a/new/1.md"), id("a/new/sub/2.md"), id("a/older.md")])
    #expect(moved.views == [id("a/new/1.md"): reading])
    #expect(moved.expanded == [id("a/new/sub").path])
    #expect(window.workspaces[id("a")]!.strip.activeFile == id("a/new/1.md"))
    #expect(window.workspaces[id("a")]!.expanded == [id("a/new").path])
    #expect(session.favorites == [id("a/new")])
    #expect(session.recents == [id("a/new/sub"), id("a/new"), id("a"), id("a/new/closed")])
    #expect(session.closed.map(\.folder) == [id("a/new/closed")])
    #expect(session.closed[0].strip.activeFile == id("a/new/closed/z.md"))
}

@Test func renamingOntoATabLeftBehindElsewhereKeepsOneLiveCopy() {
    var session = AppSession()
    let stale = session.newWindow(folder: a)
    session.open("gone.md", in: stale)
    let w = session.newWindow(folder: b)
    session.open("here.md", in: w)
    // The tab left behind is reported: the app may still hold unsaved text for it.
    #expect(session.rename(id("here.md"), to: id("gone.md")) == [id("gone.md")])
    #expect(session.files(w) == [id("gone.md")])
    #expect(session.files(stale).isEmpty)
}

@Test func aFolderMovedOutOfTheWorkspaceIsNoLongerExpandedThere() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.setExpanded(id("a/sub"), true, in: w)
    session.rename(id("a/sub"), to: id("b/sub"))
    #expect(session.shown(w).expanded.isEmpty)
}

@Test func renamingOnlyTheLetterCaseFollows() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.open("a/note.md", in: w)
    session.setView(reading, for: id("a/note.md"), in: w)
    session.rename(id("a/note.md"), to: id("a/Note.md"))
    #expect(session.files(w).map(\.path) == ["/nonexistent/a/Note.md"])
    #expect(session.shown(w).views[id("a/Note.md")] == reading)
}

// MARK: - Fix round 1

@Test func aNewWindowOnAFolderAnotherShowsLeavesTheClosedSetAlone() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/1.md", in: first)
    _ = session.newWindow(folder: a)
    session.closeWindow(first)
    let third = session.newWindow(folder: a)
    #expect(session.files(third).isEmpty)
    #expect(session.closed.map { $0.strip.activeFile } == [id("a/1.md")])
}

@Test func aFileOnlyRememberedClosesNoLiveTab() {
    var session = AppSession()
    let shut = session.newWindow(folder: a)
    session.open("x.md", in: shut)
    session.open("y.md", in: shut)
    session.closeWindow(shut)
    let w = session.newWindow(folder: b)
    session.open("y.md", in: w)

    #expect(session.rename(id("x.md"), to: id("y.md")).isEmpty)
    #expect(session.files(w) == [id("y.md")])
    #expect(session.closed.flatMap { $0.strip.items.flatMap(\.files) } == [id("y.md")])
}

/// A window with a folder "new" that is gone from the disk and one "old" about to be renamed to it,
/// left showing `shown`.
private func twoFolders(showing shown: String) -> (session: AppSession, window: UUID) {
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/new"))
    for file in ["new/1.md", "new/2.md", "keep.md", "new/pin.md"] { session.open(file, in: w) }
    session.changeStrip(w) { strip in
        strip.setPinned(strip.items[3].id, true)
        strip.open(id("new/temp.md"), permanent: false)
    }
    session.setView(reading, for: id("keep.md"), in: w)
    session.setExpanded(id("new/sub"), true, in: w)

    session.switchFolder(w, to: URL(filePath: "/nonexistent/old"))
    for file in ["old/1.md", "old/3.md", "other.md", "old/pin.md"] { session.open(file, in: w) }
    session.changeStrip(w) { strip in
        strip.pile(item: strip.items[1].id, onto: strip.items[2].id)
        strip.setPinned(strip.items.last!.id, true)
        strip.open(id("old/temp2.md"), permanent: false)
        strip.select(file: id("other.md"))
    }
    session.setExpanded(id("old/more"), true, in: w)
    session.switchFolder(w, to: URL(filePath: "/nonexistent/" + shown))
    return (session, w)
}

private func paths(_ strip: TabStrip) -> [[String]] {
    strip.items.map { $0.files.map { String($0.path.dropFirst("/nonexistent/".count)) } }
}

@Test func foldersThatBecomeOneAreJoinedTheShownOneLeading() {
    var (session, w) = twoFolders(showing: "new")
    let shown = session.shown(w)
    #expect(session.rename(id("old"), to: id("new")).subtracting([id("new/1.md"), id("new/pin.md")]).isEmpty)

    let joined = session.shown(w)
    #expect(session.window(w).workspaces.count == 1)
    #expect(paths(joined.strip) == [["new/pin.md"], ["new/temp.md"], ["new/1.md"], ["new/2.md"], ["keep.md"],
                                    ["other.md", "new/3.md"], ["new/temp2.md"]])
    #expect(joined.strip.activeFile == shown.strip.activeFile)
    #expect(joined.strip.items.filter(\.isTemporary).map(\.front) == [id("new/temp.md")])
    #expect(joined.views == [id("keep.md"): reading])
    #expect(joined.expanded == [id("new/sub").path, id("new/more").path])
}

@Test func foldersThatBecomeOneOffScreenAreLedByTheMovedOne() {
    var (session, w) = twoFolders(showing: "elsewhere")
    session.rename(id("old"), to: id("new"))
    let joined = session.window(w).workspaces[id("new")]!
    #expect(paths(joined.strip) == [["new/pin.md"], ["new/1.md"], ["other.md", "new/3.md"], ["new/temp2.md"],
                                    ["new/temp.md"], ["new/2.md"], ["keep.md"]])
    #expect(joined.strip.activeFile == id("other.md"))
    #expect(joined.strip.items.filter(\.isTemporary).map(\.front) == [id("new/temp2.md")])
    #expect(joined.views == [id("keep.md"): reading])
}

@Test(arguments: ["new", "old"])
func joinedTabsOfOneFileStayPermanentAndPinnedWhicheverFolderLeads(_ shown: String) {
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/new"))
    // 1 is temporary here and permanent there, 2 the other way round; 3 is pinned here, 4 there.
    for folder in ["new", "old"] {
        if folder == "old" { session.switchFolder(w, to: URL(filePath: "/nonexistent/old")) }
        session.changeStrip(w) { strip in
            let temporary = folder == "new" ? "/1.md" : "/2.md"
            for file in ["/1.md", "/2.md", "/3.md", "/4.md"] where file != temporary {
                strip.open(id(folder + file), permanent: true)
            }
            strip.open(id(folder + temporary), permanent: false)
            let pinned = id(folder + (folder == "new" ? "/3.md" : "/4.md"))
            strip.setPinned(strip.items.first { $0.front == pinned }!.id, true)
        }
    }
    session.switchFolder(w, to: URL(filePath: "/nonexistent/" + shown))
    session.rename(id("old"), to: id("new"))

    let items = session.window(w).workspaces[id("new")]!.strip.items
    #expect(items.count == 4)
    #expect(items.map(\.isPinned) == [true, true, false, false])
    #expect(Set(items.filter(\.isPinned).map(\.front)) == [id("new/3.md"), id("new/4.md")])
    #expect(!items.contains { $0.isTemporary })
}

@Test func closedSetsThatBecomeOneAreJoinedInTheNewerPlace() {
    var session = AppSession()
    for folder in ["new", "between", "old"] {
        let w = session.newWindow(folder: URL(filePath: "/nonexistent/" + folder))
        session.open(folder + "/\(folder).md", in: w)
        session.open(folder + "/same.md", in: w)
        session.closeWindow(w)
    }
    session.rename(id("old"), to: id("new"))
    #expect(session.closed.map(\.folder) == [id("new"), id("between")])
    #expect(paths(session.closed[0].strip) == [["new/old.md"], ["new/same.md"], ["new/new.md"]])
}

@Test(arguments: ["new", "old", "elsewhere"])
func inAJoinTheViewOfTheMovedFileWins(_ shown: String) {
    var session = AppSession()
    let w = session.newWindow(folder: URL(filePath: "/nonexistent/new"))
    session.open("new/1.md", in: w)
    session.setView(ViewState(head: 1), for: id("new/1.md"), in: w)
    session.switchFolder(w, to: URL(filePath: "/nonexistent/old"))
    session.open("old/1.md", in: w)
    session.setView(reading, for: id("old/1.md"), in: w)
    session.switchFolder(w, to: URL(filePath: "/nonexistent/" + shown))
    session.rename(id("old"), to: id("new"))
    #expect(session.window(w).workspaces[id("new")]!.views == [id("new/1.md"): reading])
}

@Test func anOlderMovedClosedSetStillLeadsTheJoinInTheNewerPlace() {
    var session = AppSession()
    for folder in ["old", "between", "new"] {
        let w = session.newWindow(folder: URL(filePath: "/nonexistent/" + folder))
        session.open(folder + "/\(folder).md", in: w)
        session.open(folder + "/same.md", in: w)
        session.closeWindow(w)
    }
    session.rename(id("old"), to: id("new"))
    #expect(session.closed.map(\.folder) == [id("new"), id("between")])
    #expect(paths(session.closed[0].strip) == [["new/old.md"], ["new/same.md"], ["new/new.md"]])
    #expect(session.closed[0].strip.activeFile == id("new/same.md"))
}

@Test func renamingOntoARememberedFolderListsItOnce() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.switchFolder(w, to: b)
    session.switchFolder(w, to: c)
    session.setFavorite(a, true)
    session.setFavorite(b, true)
    session.rename(id("a"), to: id("b"))
    #expect(session.favorites == [id("b")])
    #expect(session.recents == [id("c"), id("b")])
    #expect(session.window(w).history == [id("b")])
    #expect(session.window(w).workspaces.count == 2)
    session.rename(id("b"), to: id("c"))
    #expect(session.window(w).history.isEmpty)
}

@Test func aChangeThatWouldOpenAFileASecondTimeIsRefusedWhole() {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("taken.md", in: first)
    let second = session.newWindow(folder: b)
    session.open("mine.md", in: second)
    let before = session.shown(second)
    let refused = session.changeStrip(second) { strip in
        strip.open(id("new.md"), permanent: true)
        strip.open(id("taken.md"), permanent: true)
    }
    #expect(!refused)
    #expect(session.shown(second) == before)
    let accepted = session.changeStrip(second) { $0.open(id("new.md"), permanent: true) }
    #expect(accepted)
    #expect(session.files(second) == [id("mine.md"), id("new.md")])
    let unknown = session.changeStrip(UUID()) { _ in }
    #expect(!unknown)
}

// MARK: - At random

/// SplitMix64: the same steps on every run.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Test func renamingOntoUsedFoldersLosesNoFileUnreported() {
    let folders = ["a", "b", "a/s", "b/s", "c"]
    let files = folders.flatMap { [$0 + "/1.md", $0 + "/2.md"] }
    var failures: [String] = []
    for seed in 0..<600 as Range<UInt64> {
        var random = Seeded(state: seed)
        var session = AppSession()
        func any<T>(_ list: [T]) -> T { list.randomElement(using: &random)! }
        func folder() -> URL { URL(filePath: "/nonexistent/" + any(folders)) }
        func open() -> Set<FileID> { session.windows.reduce(into: []) { $0.formUnion(session.openFiles(in: $1.id)) } }

        for step in 0..<60 {
            let before = open()
            var mayClose = false
            var moved: (FileID) -> FileID = { $0 }
            var reported: Set<FileID> = []
            let window = session.windows.isEmpty ? nil : any(session.windows.map(\.id))
            switch (window, Int.random(in: 0..<12, using: &random)) {
            case (nil, _), (_, 0): _ = session.newWindow(folder: folder())
            case (let w?, 1): session.switchFolder(w, to: folder())
            case (let w?, 2): session.flipBack(w)
            case (let w?, 3): session.closeWindow(w); mayClose = true
            case (let w?, 4), (let w?, 5): session.open(any(files), in: w)
            case (let w?, 6):
                let file = id(any(files))
                session.changeStrip(w) { $0.open(file, permanent: false) }
                mayClose = true
            case (let w?, 7):
                session.changeStrip(w) { strip in
                    guard !strip.items.isEmpty else { return }
                    let item = any(strip.items.map(\.id))
                    switch Int.random(in: 0..<3, using: &random) {
                    case 0: strip.setPinned(item, true)
                    case 1: strip.pile(item: item, onto: any(strip.items.map(\.id)))
                    default: strip.close(item: item)
                    }
                }
                mayClose = true
            default:
                let isFolder = Bool.random(using: &random)
                let old = id(any(isFolder ? folders : files)), new = id(any(isFolder ? folders : files))
                // Nothing can be moved into itself.
                guard old != new, !new.isBelow(old), !old.isBelow(new) else { continue }
                moved = { $0.following(old, to: new) }
                reported = session.rename(old, to: new)
            }
            let after = open()
            if !mayClose, let lost = before.first(where: { !after.contains(moved($0)) && !reported.contains($0) }) {
                failures.append("seed \(seed) step \(step): lost \(lost.path)")
            }
            let perWindow = session.windows.map { session.openFiles(in: $0.id).count }.reduce(0, +)
            if perWindow != after.count { failures.append("seed \(seed) step \(step): a file in two windows") }
            let strips = session.windows.flatMap { $0.workspaces.values.map(\.strip) } + session.closed.map(\.strip)
            for strip in strips {
                let held = strip.items.flatMap(\.files), pinned = strip.items.map(\.isPinned)
                if Set(held).count != held.count || Set(strip.recent) != Set(held)
                    || strip.items.count(where: \.isTemporary) > 1 || pinned != pinned.sorted(by: { $0 && !$1 }) {
                    failures.append("seed \(seed) step \(step): a broken strip")
                }
            }
            if Set(session.closed.map(\.folder)).count != session.closed.count {
                failures.append("seed \(seed) step \(step): a folder closed twice")
            }
        }
    }
    #expect(failures.isEmpty, "\(failures.count): \(failures.prefix(3))")
}

// MARK: - For the window

@Test func aForgottenFolderLeavesTheFavoritesAndTheRecentOnes() {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    session.switchFolder(w, to: b)
    session.setFavorite(a, true)
    session.forget(id("a"))
    #expect(session.recents == [id("b")] && session.favorites.isEmpty)
    // Its tabs are not touched.
    #expect(session.window(w).history == [id("a")])
}

@Test func eachFolderKeepsItsSidebarWidthAlsoWhenSaved() throws {
    var session = AppSession()
    let w = session.newWindow(folder: a)
    func resize(_ width: Double) { session.setLayout(w, frame: .zero, sidebarHidden: nil, sidebarWidth: width) }
    resize(300)
    session.switchFolder(w, to: b)
    // One that has none yet looks like the last.
    #expect(session.shown(w).sidebarWidth == nil && session.window(w).sidebarWidth == 300)
    resize(200)
    session.flipBack(w)
    #expect(session.shown(w).sidebarWidth == 300)
    let saved = try JSONDecoder().decode(AppSession.self, from: JSONEncoder().encode(session))
    #expect(saved == session)
}

// MARK: - Names of saved folders

@Test func aSavedFolderCanHaveAName() {
    var session = AppSession()
    session.setFolderName(FileID(a), "Thesis")
    #expect(session.folderNames.isEmpty)
    session.setFavorite(a, true)
    session.setFolderName(FileID(a), "  Thesis ")
    #expect(session.folderNames == [FileID(a): "Thesis"])
    session.setFolderName(FileID(a), " ")
    #expect(session.folderNames.isEmpty)
    session.setFolderName(FileID(a), "Thesis")
    session.setFavorite(a, false)
    #expect(session.folderNames.isEmpty)
    session.setFavorite(a, true)
    session.setFolderName(FileID(a), "Thesis")
    session.forget(FileID(a))
    #expect(session.folderNames.isEmpty)
}

@Test func aNameFollowsItsFolder() {
    var session = AppSession()
    session.setFavorite(a, true)
    session.setFolderName(FileID(a), "Thesis")
    session.rename(FileID(a), to: FileID(c))
    #expect(session.favorites == [FileID(c)] && session.folderNames == [FileID(c): "Thesis"])
}

@Test func aFoundFolderTakesThePlaceOfTheLostOne() {
    var session = AppSession()
    session.setFavorite(a, true)
    session.setFavorite(b, true)
    session.setFolderName(FileID(a), "Thesis")
    session.replaceFavorite(FileID(a), with: FileID(c))
    #expect(session.favorites == [FileID(c), FileID(b)] && session.folderNames == [FileID(c): "Thesis"])
    // One that is saved already.
    session.replaceFavorite(FileID(c), with: FileID(b))
    #expect(session.favorites == [FileID(b)] && session.folderNames == [FileID(b): "Thesis"])
}

@Test func namesAreSavedAndDamagedOnesDropped() throws {
    func named(_ order: [URL]) -> AppSession {
        var session = AppSession()
        session.setFavorite(b, true)
        session.setFavorite(a, true)
        for folder in order { session.setFolderName(FileID(folder), folder.lastPathComponent) }
        return session
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(named([a, b]))
    #expect(try encoder.encode(named([b, a])) == data)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let list = try #require(json["folderNames"] as? [[String: String]])
    #expect(list.map { $0["folder"] } == ["/nonexistent/a", "/nonexistent/b"])
    #expect(try JSONDecoder().decode(AppSession.self, from: data) == named([a, b]))

    func opened(_ json: String) throws -> AppSession {
        try JSONDecoder().decode(AppSession.self, from: Data(json.utf8))
    }
    let old = try opened(#"{"favorites": [{"path": "/nonexistent/a"}]}"#)
    #expect(old.favorites == [FileID(a)] && old.folderNames.isEmpty)
    let damaged = try opened(#"""
        {"favorites": [{"path": "/nonexistent/a"}], "folderNames": [{"folder": "/nonexistent/a", "name": "Thesis"},
         {"name": 3}, 7, {"folder": "/nonexistent/b", "name": "Not saved"}]}
        """#)
    #expect(damaged.folderNames == [FileID(a): "Thesis"])
}

@Test func theAnswerAboutTectonicIsKept() throws {
    var session = AppSession()
    #expect(session.preferences.tectonicMayDownload == nil)
    session.preferences.tectonicMayDownload = false
    let back = try JSONDecoder().decode(AppSession.self, from: JSONEncoder().encode(session))
    #expect(back.preferences.tectonicMayDownload == false)
}
