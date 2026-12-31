import Foundation
import Testing
@testable import MarkITDownCore

private func file(_ path: String) -> FileID { FileID(URL(filePath: "/w/" + path)) }

private let a = file("a.md"), b = file("b.md"), c = file("c.md"), d = file("d.md"), e = file("e.md")

/// Permanent tabs in the order given; the last one is active.
private func strip(_ files: FileID...) -> TabStrip {
    var strip = TabStrip()
    for file in files { strip.open(file, permanent: true) }
    return strip
}

private func id(_ strip: TabStrip, _ file: FileID) -> UUID {
    strip.items.first { $0.files.contains(file) }!.id
}

private func layout(_ strip: TabStrip) -> [[FileID]] { strip.items.map(\.files) }

struct TabStripTests {
    @Test func fileIDIsTheStandardizedPath() throws {
        #expect(FileID(URL(filePath: "/w/x/../a.md")) == a)
        #expect(a.path == "/w/a.md")
        #expect(a.url.path == "/w/a.md")
        #expect(!a.url.hasDirectoryPath)
        // A saved one keeps what was stored.
        let saved = try JSONDecoder().decode(FileID.self, from: Data(#"{"path":"/w/x/../a.md"}"#.utf8))
        #expect(saved.path == "/w/x/../a.md")
    }

    @Test func dropZones() {
        #expect([0, 0.24, 0.25, 0.5, 0.75, 0.76, 1].map(DropZone.at)
            == [.before, .before, .onto, .onto, .onto, .after, .after])
    }

    @Test func aTemporaryOpenReplacesTheTemporaryTabInItsPlace() {
        var tabs = strip(a)
        tabs.open(b, permanent: false)
        tabs.open(c, permanent: true)
        tabs.select(file: a)
        tabs.open(d, permanent: false)
        #expect(layout(tabs) == [[a], [d], [c]])
        #expect(tabs.items.map(\.isTemporary) == [false, true, false])
        #expect(tabs.activeFile == d)
        #expect(tabs.recent == [d, a, c])
    }

    @Test func newTabsOpenRightOfTheActiveOneButNeverAmongThePinned() {
        var tabs = strip(a, b, c)
        tabs.select(file: a)
        tabs.open(d, permanent: true)
        #expect(layout(tabs) == [[a], [d], [b], [c]])
        tabs.setPinned(id(tabs, a), true)
        tabs.setPinned(id(tabs, d), true)
        tabs.select(file: a)
        tabs.open(e, permanent: true)
        #expect(layout(tabs) == [[a], [d], [e], [b], [c]])
    }

    @Test func openingAnOpenFileSelectsItAndOnlyPermanentChangesItsState() {
        var tabs = strip(a)
        tabs.open(b, permanent: false)
        tabs.select(file: a)
        tabs.open(b, permanent: false)
        #expect(tabs.activeFile == b)
        #expect(tabs.items[1].isTemporary)
        tabs.open(b, permanent: true)
        #expect(!tabs.items[1].isTemporary)
        tabs.open(b, permanent: false)
        #expect(!tabs.items[1].isTemporary)
        #expect(layout(tabs) == [[a], [b]])
    }

    @Test func openingAFileInAPileSelectsItThere() {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.select(file: c)
        tabs.open(a, permanent: false)
        #expect(layout(tabs) == [[a, b], [c]])
        #expect(tabs.items[0].front == a)
        #expect(tabs.activeFile == a)
        tabs.select(file: c)
        tabs.select(id(tabs, a))
        #expect(tabs.activeFile == a)
    }

    @Test func makePermanentKeepsTheTab() {
        var tabs = TabStrip()
        tabs.open(a, permanent: false)
        tabs.makePermanent(a)
        tabs.open(b, permanent: false)
        #expect(layout(tabs) == [[a], [b]])
    }

    @Test func droppingATabOnATabPilesAtTheTarget() {
        var tabs = strip(a)
        tabs.open(b, permanent: false)
        tabs.open(c, permanent: true)
        let target = id(tabs, b)
        tabs.pile(item: id(tabs, a), onto: target)
        #expect(layout(tabs) == [[b, a], [c]])
        #expect(tabs.items[0].id == target)
        #expect(tabs.items[0].front == a)
        #expect(tabs.items[0].isPile)
        #expect(!tabs.items[0].isTemporary)
        #expect(tabs.active == target)
        #expect(tabs.recent == [a, c, b])
    }

    @Test func pilesJoinKeepingTheTargetsNameAndPin() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.pile(item: id(tabs, d), onto: id(tabs, c))
        tabs.name(id(tabs, c), "dropped")
        tabs.setPinned(id(tabs, c), true)
        var unnamedTarget = tabs
        unnamedTarget.pile(item: id(tabs, c), onto: id(tabs, a))
        #expect(layout(unnamedTarget) == [[a, b, c, d]])
        #expect(unnamedTarget.items[0].pileName == "dropped")
        #expect(!unnamedTarget.items[0].isPinned)
        tabs.name(id(tabs, a), "target")
        tabs.pile(item: id(tabs, a), onto: id(tabs, c))
        #expect(layout(tabs) == [[c, d, a, b]])
        #expect(tabs.items[0].pileName == "dropped")
        #expect(tabs.items[0].isPinned)
        #expect(tabs.items[0].front == b)
    }

    @Test func aFileFromTheTreeJoinsThePile() {
        var tabs = strip(a, b)
        tabs.pile(file: c, onto: id(tabs, a))
        #expect(layout(tabs) == [[a, c], [b]])
        #expect(tabs.activeFile == c)
        #expect(tabs.recent == [c, b, a])
    }

    @Test func aFileOpenElsewhereMovesIntoThePile() {
        var tabs = strip(a, b, c, d, e)
        tabs.pile(item: id(tabs, c), onto: id(tabs, b))
        tabs.pile(item: id(tabs, d), onto: id(tabs, b))
        tabs.name(id(tabs, b), "bcd")
        // Out of a pile of three, which keeps its name.
        tabs.pile(file: c, onto: id(tabs, a))
        #expect(layout(tabs) == [[a, c], [b, d], [e]])
        #expect(tabs.items[1].pileName == "bcd")
        // Out of a pile of two, which becomes a normal tab.
        tabs.pile(file: b, onto: id(tabs, e))
        #expect(layout(tabs) == [[a, c], [d], [e, b]])
        #expect(tabs.items[1].pileName == nil)
        // A tab left empty disappears.
        tabs.pile(file: d, onto: id(tabs, a))
        #expect(layout(tabs) == [[a, c, d], [e, b]])
        #expect(tabs.activeFile == d)
    }

    @Test func droppingOnItselfChangesNothing() {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.select(file: c)
        let before = tabs
        tabs.pile(item: id(tabs, a), onto: id(tabs, a))
        tabs.pile(file: a, onto: id(tabs, a))
        tabs.pile(file: c, onto: id(tabs, c))
        #expect(tabs == before)
    }

    @Test func pullingOutOfATwoFilePileLeavesANormalTab() {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.name(id(tabs, a), "ab")
        tabs.pull(file: b, before: nil)
        #expect(layout(tabs) == [[a], [c], [b]])
        #expect(tabs.items[0].pileName == nil)
        #expect(!tabs.items[0].isPile)
        #expect(tabs.items[0].front == a)
        #expect(tabs.activeFile == b)
        #expect(!tabs.items[2].isPinned && !tabs.items[2].isTemporary)
    }

    @Test func pullingBeforeAPinnedTabGoesAfterThePinnedOnes() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, d), onto: id(tabs, c))
        tabs.setPinned(id(tabs, a), true)
        tabs.setPinned(id(tabs, c), true)
        tabs.pull(file: d, before: id(tabs, a))
        #expect(layout(tabs) == [[a], [c], [d], [b]])
        #expect(tabs.items.map(\.isPinned) == [true, true, false, false])
    }

    @Test func pullingALoneFileOnlyMovesIt() {
        var tabs = strip(a, b)
        tabs.open(c, permanent: false)
        tabs.select(file: a)
        tabs.pull(file: c, before: id(tabs, a))
        #expect(layout(tabs) == [[c], [a], [b]])
        #expect(tabs.items[0].isTemporary)
        #expect(tabs.activeFile == a)
    }

    @Test func unpileAllPutsTheFilesInThePilesPlace() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, c), onto: id(tabs, b))
        tabs.setPinned(id(tabs, b), true)
        tabs.select(file: b)
        tabs.unpile(id(tabs, b))
        #expect(layout(tabs) == [[b], [c], [a], [d]])
        #expect(tabs.items.map(\.isPinned) == [true, true, false, false])
        #expect(tabs.activeFile == b)
        #expect(tabs.items.allSatisfy { $0.pileName == nil && !$0.isTemporary })
    }

    @Test func closingTheActiveTabSelectsTheRightNeighbourElseTheLeft() {
        var tabs = strip(a, b, c)
        tabs.select(file: b)
        tabs.close(file: b)
        #expect(tabs.activeFile == c)
        tabs.close(item: id(tabs, c))
        #expect(tabs.activeFile == a)
        tabs.close(file: a)
        #expect(tabs == TabStrip())
    }

    @Test func closingAnotherTabLeavesTheActiveOneAlone() {
        var tabs = strip(a, b, c)
        tabs.close(file: a)
        #expect(tabs.activeFile == c)
        #expect(tabs.recent == [c, b])
    }

    @Test func closingTheFrontOfAPileShowsItsMostRecentlyUsedFile() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.pile(item: id(tabs, c), onto: id(tabs, a))
        tabs.select(file: a)
        tabs.select(file: c)
        tabs.close(file: c)
        #expect(tabs.activeFile == a)
        #expect(layout(tabs) == [[a, b], [d]])
        // The same when the pile is not the active tab.
        tabs.select(file: b)
        tabs.select(file: d)
        tabs.close(file: b)
        #expect(tabs.items[0].front == a)
        #expect(tabs.activeFile == d)
    }

    @Test func closeOthersAndCloseAllLeaveThePinnedOnes() {
        var tabs = strip(a, b, c, d)
        tabs.setPinned(id(tabs, a), true)
        tabs.select(file: d)
        tabs.closeOthers(than: id(tabs, b))
        #expect(layout(tabs) == [[a], [b]])
        #expect(tabs.activeFile == b)
        tabs.select(file: a)
        tabs.open(c, permanent: true)
        tabs.closeAll()
        #expect(layout(tabs) == [[a]])
        #expect(tabs.activeFile == a)
        let before = tabs
        tabs.closeAll()
        #expect(tabs == before)
        tabs.close(item: id(tabs, a))
        #expect(tabs == TabStrip())
    }

    @Test func pinnedTabsStayLeftWhateverMoveAsks() {
        var tabs = strip(a, b, c, d)
        tabs.open(e, permanent: false)
        tabs.setPinned(id(tabs, c), true)
        tabs.setPinned(id(tabs, e), true)
        #expect(layout(tabs) == [[c], [e], [a], [b], [d]])
        #expect(!tabs.items[1].isTemporary)
        tabs.move(item: id(tabs, c), before: nil)
        #expect(layout(tabs) == [[e], [c], [a], [b], [d]])
        tabs.move(item: id(tabs, d), before: id(tabs, e))
        #expect(layout(tabs) == [[e], [c], [d], [a], [b]])
        tabs.move(item: id(tabs, d), before: nil)
        #expect(layout(tabs) == [[e], [c], [a], [b], [d]])
        tabs.setPinned(id(tabs, e), false)
        #expect(layout(tabs) == [[c], [e], [a], [b], [d]])
    }

    @Test func onlyAPileTakesAName() {
        var tabs = strip(a, b, c)
        tabs.name(id(tabs, c), "alone")
        #expect(tabs.items[2].pileName == nil)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.name(id(tabs, a), "ab")
        #expect(tabs.items[0].pileName == "ab")
        tabs.name(id(tabs, a), "")
        #expect(tabs.items[0].pileName == nil)
    }

    @Test func pileTabsFromThisFolder() {
        let other = file("sub/x.md")
        var tabs = strip(a, other, b, c, d)
        tabs.pile(item: id(tabs, d), onto: id(tabs, c))
        tabs.open(e, permanent: false)
        tabs.setPinned(id(tabs, b), true)
        tabs.select(file: other)
        tabs.pileFolder(of: a)
        // The pinned tab, the other pile and the other folder stay.
        #expect(layout(tabs) == [[b], [a, e], [other], [c, d]])
        #expect(!tabs.items[1].isTemporary)
        #expect(tabs.items[1].front == a)
        #expect(tabs.activeFile == other)
        let before = tabs
        tabs.pileFolder(of: other)
        tabs.pileFolder(of: a)
        #expect(tabs == before)
    }

    @Test func pilingAFolderKeepsShowingTheActiveFile() {
        var tabs = strip(a, b, c)
        tabs.pileFolder(of: a)
        #expect(layout(tabs) == [[a, b, c]])
        #expect(tabs.activeFile == c)
    }

    @Test func renameFollowsTheFile() {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.rename(b, to: d)
        #expect(layout(tabs) == [[a, d], [c]])
        #expect(tabs.activeFile == d)
        #expect(tabs.recent == [d, c, a])
    }

    @Test func renamingOntoAnOpenFileMakesThemOne() {
        var tabs = strip(a, b, c)
        tabs.rename(a, to: c)
        #expect(layout(tabs) == [[c], [b]])
        #expect(tabs.activeFile == c)
        #expect(tabs.recent == [c, b])
        // Within one pile.
        tabs.pile(item: id(tabs, b), onto: id(tabs, c))
        tabs.name(id(tabs, c), "cb")
        tabs.rename(c, to: b)
        #expect(layout(tabs) == [[b]])
        #expect(tabs.items[0].front == b)
        #expect(tabs.items[0].pileName == nil)
        #expect(tabs.recent == [b])
    }

    @Test func aFolderIsShownOnlyWhenNamesClash() {
        let one = file("a/docs/r.md"), two = file("b/docs/r.md"), three = file("notes/r.md")
        let tabs = strip(a, one, two, three)
        #expect(tabs.label(for: a) == (name: "a.md", folder: nil))
        #expect(tabs.label(for: one) == (name: "r.md", folder: "a/docs"))
        #expect(tabs.label(for: two) == (name: "r.md", folder: "b/docs"))
        #expect(tabs.label(for: three) == (name: "r.md", folder: "notes"))
        // One path ends like the other.
        let short = FileID(URL(filePath: "/docs/s.md")), long = file("docs/s.md")
        let nested = strip(short, long)
        #expect(nested.label(for: short).folder == "docs")
        #expect(nested.label(for: long).folder == "w/docs")
        let root = FileID(URL(filePath: "/t.md"))
        #expect(strip(root, file("t.md")).label(for: root).folder == "/")
    }

    @Test func closingTheFrontSkipsToTheLastUsedNotTheFirstFile() {
        var tabs = strip(a, b, c, d)
        for other in [b, c, d] { tabs.pile(file: other, onto: id(tabs, a)) }
        tabs.select(file: b)
        tabs.select(file: d)
        tabs.close(file: d)
        #expect(tabs.activeFile == b)
    }

    @Test func unpileLeavesTheFrontActiveWhereverItIs() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, c), onto: id(tabs, b))
        tabs.select(file: c)
        tabs.unpile(id(tabs, c))
        #expect(layout(tabs) == [[a], [b], [c], [d]])
        #expect(tabs.activeFile == c)
    }

    @Test func pullingPutsTheFileInFrontOfTheTarget() {
        var tabs = strip(a, b, c, d)
        tabs.pile(item: id(tabs, d), onto: id(tabs, c))
        tabs.pull(file: d, before: id(tabs, b))
        #expect(layout(tabs) == [[a], [d], [b], [c]])
    }

    @Test func clickingAPileKeepsItsFront() {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.select(file: c)
        tabs.select(id(tabs, a))
        #expect(tabs.activeFile == b)
    }

    @Test func pilingAnOpenFileOntoAnUnknownTabKeepsItOpen() {
        var tabs = strip(a, b)
        let before = tabs
        tabs.pile(file: a, onto: UUID())
        #expect(tabs == before)
    }

    @Test func closeOthersKeepsASurvivingPinnedTabActive() {
        var tabs = strip(a, b, c)
        tabs.setPinned(id(tabs, a), true)
        tabs.select(file: a)
        tabs.closeOthers(than: id(tabs, b))
        #expect(layout(tabs) == [[a], [b]])
        #expect(tabs.activeFile == a)
    }

    @Test func renamingOntoAnOpenFileKeepsTheRenamedTabsState() {
        var temporary = strip(a, b)
        temporary.setPinned(id(temporary, a), true)
        temporary.open(c, permanent: false)
        temporary.rename(c, to: a)
        #expect(layout(temporary) == [[b], [a]])
        let merged = temporary.items.first { $0.front == a }!
        #expect(merged.isTemporary)
        #expect(!merged.isPinned)

        var pinned = strip(a, b)
        pinned.setPinned(id(pinned, a), true)
        pinned.rename(a, to: b)
        #expect(layout(pinned) == [[b]])
        #expect(pinned.items[0].isPinned)
    }

    @Test func renamingOverAFileNotOnScreenLeavesTheActiveTab() {
        var tabs = strip(a, b, c)
        tabs.rename(a, to: b)
        #expect(layout(tabs) == [[b], [c]])
        #expect(tabs.activeFile == c)
    }

    @Test func renamingOntoTheFrontOfItsOwnPileKeepsItInFront() {
        var tabs = strip(a, b, c, d)
        for other in [b, c] { tabs.pile(file: other, onto: id(tabs, a)) }
        for used in [a, b, c, d] { tabs.select(file: used) }
        tabs.rename(a, to: c)
        #expect(layout(tabs) == [[c, b], [d]])
        #expect(tabs.items[0].front == c)
        #expect(tabs.activeFile == d)
    }

    @Test func unknownIdsAndFilesChangeNothing() {
        var tabs = strip(a, b)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.open(c, permanent: false)
        let before = tabs
        let unknown = UUID()
        tabs.select(unknown)
        tabs.select(file: d)
        tabs.close(file: d)
        tabs.close(item: unknown)
        tabs.closeOthers(than: unknown)
        tabs.makePermanent(d)
        tabs.setPinned(unknown, true)
        tabs.move(item: unknown, before: nil)
        tabs.move(item: id(tabs, c), before: unknown)
        tabs.pile(item: unknown, onto: id(tabs, c))
        tabs.pile(item: id(tabs, c), onto: unknown)
        tabs.pile(file: d, onto: unknown)
        tabs.pull(file: d, before: nil)
        tabs.pull(file: a, before: unknown)
        tabs.unpile(unknown)
        tabs.name(unknown, "x")
        tabs.pileFolder(of: d)
        tabs.rename(d, to: a)
        #expect(tabs == before)
    }

    @Test func aSavedStripComesBackTheSame() throws {
        var tabs = strip(a, b, c)
        tabs.pile(item: id(tabs, b), onto: id(tabs, a))
        tabs.name(id(tabs, a), "ab")
        tabs.setPinned(id(tabs, c), true)
        tabs.open(d, permanent: false)
        let data = try JSONEncoder().encode(tabs)
        #expect(try JSONDecoder().decode(TabStrip.self, from: data) == tabs)
    }

    @Test(arguments: [1, 2, 3, 20261230] as [UInt64])
    func randomOperationsKeepTheRules(seed: UInt64) {
        var random = SplitMix64(state: seed)
        var tabs = TabStrip()
        let files = ["a", "b", "c", "d", "sub/a", "sub/b", "sub/e", "other/sub/a"].map { file($0 + ".md") }
        var changed: Set<Int> = []
        for step in 0..<2_000 {
            // Unknown ids and files that are not open come up too.
            func anyFile() -> FileID { files.randomElement(using: &random)! }
            func anyItem() -> UUID {
                let ids = tabs.items.map(\.id)
                return Int.random(in: 0...ids.count, using: &random) == ids.count
                    ? UUID() : ids.randomElement(using: &random)!
            }
            func anyTarget() -> UUID? { Bool.random(using: &random) ? anyItem() : nil }

            let before = tabs
            let operation = Int.random(in: 0..<18, using: &random)
            switch operation {
            case 0: tabs.open(anyFile(), permanent: Bool.random(using: &random))
            case 1: tabs.select(anyItem())
            case 2: tabs.select(file: anyFile())
            case 3: tabs.close(file: anyFile())
            case 4: tabs.close(item: anyItem())
            case 5: if Int.random(in: 0..<4, using: &random) == 0 { tabs.closeOthers(than: anyItem()) }
            case 6: if Int.random(in: 0..<4, using: &random) == 0 { tabs.closeAll() }
            case 7: tabs.makePermanent(anyFile())
            case 8: tabs.setPinned(anyItem(), Bool.random(using: &random))
            case 9: tabs.move(item: anyItem(), before: anyTarget())
            case 10: tabs.pile(item: anyItem(), onto: anyItem())
            case 11: tabs.pile(file: anyFile(), onto: anyItem())
            case 12: tabs.pull(file: anyFile(), before: anyTarget())
            case 13: tabs.unpile(anyItem())
            case 14: tabs.name(anyItem(), Bool.random(using: &random) ? "n" : nil)
            case 15: tabs.pileFolder(of: anyFile())
            case 16: tabs.rename(anyFile(), to: anyFile())
            default: tabs.open(anyFile(), permanent: false)
            }
            if tabs != before { changed.insert(operation) }

            let broken = brokenRules(tabs)
            guard broken.isEmpty else {
                Issue.record("seed \(seed), step \(step), operation \(operation): \(broken)")
                return
            }
        }
        // Otherwise an operation that never does anything would pass.
        #expect(changed.count == 18, "seed \(seed) changed only with \(changed.sorted())")
    }
}

private func brokenRules(_ tabs: TabStrip) -> [String] {
    let files = tabs.items.flatMap(\.files)
    let pinned = tabs.items.map(\.isPinned)
    let rules: [(String, Bool)] = [
        ("a file appears twice", Set(files).count == files.count),
        ("an id appears twice", Set(tabs.items.map(\.id)).count == tabs.items.count),
        ("an empty item", tabs.items.allSatisfy { !$0.files.isEmpty }),
        ("front is not in files", tabs.items.allSatisfy { $0.files.contains($0.front) }),
        ("no active item", tabs.items.isEmpty ? tabs.active == nil : tabs.items.contains { $0.id == tabs.active }),
        ("two temporary items", tabs.items.count(where: \.isTemporary) <= 1),
        ("a temporary pile or pin", tabs.items.allSatisfy { !$0.isTemporary || (!$0.isPile && !$0.isPinned) }),
        ("a pinned item right of another", pinned == pinned.sorted { $0 && !$1 }),
        ("a name outside a pile", tabs.items.allSatisfy { $0.isPile || $0.pileName == nil }),
        ("recent is not the open files", tabs.recent.count == files.count && Set(tabs.recent) == Set(files)),
        ("the active file is not the most recent", tabs.recent.first == tabs.activeFile),
    ]
    return rules.filter { !$0.1 }.map(\.0)
}

private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
