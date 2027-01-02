import Foundation
import Testing
@testable import MarkITDownCore

// Folders that do not exist: the session works on IDs alone.
private let a = URL(filePath: "/nonexistent/a"), b = URL(filePath: "/nonexistent/b")

private func id(_ path: String) -> FileID { FileID(URL(filePath: "/nonexistent/" + path)) }

private extension AppSession {
    mutating func open(_ path: String, in window: UUID) {
        changeStrip(window) { $0.open(id(path), permanent: true) }
    }

    // `#require` cannot hold a call that changes the session.
    mutating func pane(_ first: UUID, from source: UUID) throws -> UUID {
        let pane = addPane(to: first, from: source)
        return try #require(pane)
    }

    func window(_ window: UUID) -> WindowState { windows.first { $0.id == window }! }
    func shown(_ window: UUID) -> Workspace { let w = self.window(window); return w.workspaces[w.current]! }
    func files(_ window: UUID) -> [FileID] { shown(window).strip.items.flatMap(\.files) }
}

private let reading = ViewState(mode: .preview, anchor: 3, head: 9, topLine: 40, topOffset: 2.5, readOnly: true)

@Test func aNewPaneStartsInTheFolderOfThePaneItComesFrom() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    let third = try session.pane(first, from: second)
    #expect(session.window(first).panes == [second, third])
    #expect([first, second, third].map { session.window($0).current } == [FileID(a), FileID(b), FileID(b)])
    #expect(session.files(third).isEmpty)
    let elsewhere = session.newWindow(folder: a)
    let none = session.addPane(to: first, from: elsewhere)
    #expect(none == nil)
}

@Test func changingOnePaneLeavesTheOtherOnTheSameFolderAlone() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/one.md", in: first)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    #expect(session.window(first).current == FileID(a) && session.files(first) == [id("a/one.md")])
}

@Test func gatheringKeepsTabsOfAFolderTheOtherPaneNeverHad() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/one.md", in: first)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    session.open("b/two.md", in: second)
    session.setView(reading, for: id("b/two.md"), in: second)
    session.setExpanded(id("b/sub"), true, in: second)
    session.gather(second, into: first)
    #expect(session.window(first).current == FileID(a))
    #expect(session.openFiles(in: second).isEmpty)
    session.switchFolder(first, to: b)
    #expect(session.files(first) == [id("b/two.md")])
    #expect(session.shown(first).views[id("b/two.md")] == reading)
    #expect(session.shown(first).expanded == [id("b/sub").path])
}

@Test func gatheringCanBeReachedByGoingBack() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    session.open("a/one.md", in: first)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    session.open("b/two.md", in: second)
    session.gather(second, into: first)
    session.flipBack(first)
    #expect(session.window(first).current == FileID(b))
}

@Test func anEmptyPaneShowsWhatIsGatheredIntoIt() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    session.open("b/two.md", in: second)
    session.gather(second, into: first)
    #expect(session.window(first).current == FileID(b) && session.files(first) == [id("b/two.md")])
}

@Test func anEmptyPaneGoesToTabsThatTheLeavingOneHadElsewhere() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a), c = URL(filePath: "/nonexistent/c")
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    session.open("b/two.md", in: second)
    session.switchFolder(second, to: c)
    session.gather(second, into: first)
    #expect(session.window(first).current == FileID(b) && session.files(first) == [id("b/two.md")])

    // Tabs that came into the folder it shows are something to show.
    let third = try session.pane(first, from: first)
    let empty = session.newWindow(folder: a)
    session.switchFolder(third, to: a)
    session.open("a/one.md", in: third)
    session.switchFolder(third, to: c)
    session.open("c/three.md", in: third)
    session.switchFolder(third, to: b)
    session.gather(third, into: empty)
    #expect(session.window(empty).current == FileID(a) && session.files(empty) == [id("a/one.md")])
}

@Test func panesComeBackWithTheirOwnFolders() throws {
    var session = AppSession()
    let first = session.newWindow(folder: a)
    let second = try session.pane(first, from: first)
    session.switchFolder(second, to: b)
    let again = try JSONDecoder().decode(AppSession.self, from: JSONEncoder().encode(session))
    #expect(again == session)
}

@Test func gatheringLosesNoTabAndHidesNone() {
    var random = Seeded(state: 7)
    for _ in 0..<200 {
        var session = AppSession()
        let first = session.newWindow(folder: a), folders = [a, b, URL(filePath: "/nonexistent/c")]
        var panes = [first]
        for _ in 0..<2 { if let pane = session.addPane(to: first, from: panes.last!) { panes.append(pane) } }
        for step in 0..<12 {
            let pane = panes.randomElement(using: &random)!
            switch Int.random(in: 0..<4, using: &random) {
            case 0: session.switchFolder(pane, to: folders.randomElement(using: &random)!)
            case 1: session.flipBack(pane)
            default: session.open("file\(step)", in: pane)
            }
        }
        let before = session.windows.reduce(into: Set<FileID>()) { $0.formUnion(session.openFiles(in: $1.id)) }
        session.gather(panes[2], into: panes[1])
        session.closeWindow(panes[2])
        session.gather(panes[1], into: first)
        session.closeWindow(panes[1])
        #expect(session.windows.count == 1 && session.openFiles(in: first) == before)
        // All that holds tabs can be gone back to.
        let window = session.window(first)
        #expect(window.workspaces.filter { !$0.value.files.isEmpty }.keys.allSatisfy { ([window.current] + window.history).contains($0) })
    }
}

private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state ^ (state >> 29)
    }
}
