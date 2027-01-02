import AppKit
import MarkITDownCore

/// A window with two or three panes: part of the suite `window`.
@MainActor func checkPanes(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let window = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    window.container.reducesMotion = { true }
    for path in ["docs/README.md", "docs/notes.txt", "docs/guides/setup.md"] { await desk.open(path, in: window) }
    let setup = desk.file("docs/guides/setup.md"), ports = desk.file("docs/guides/ports.md")

    func titles(_ items: [NSMenuItem]) -> [String] { items.map(\.title) }
    func choose(_ title: String, in items: [NSMenuItem]) {
        guard let item = items.first(where: { $0.title == title }), item.isEnabled, let action = item.action else {
            return context.check("“\(title)” is in the menu", false, "\(titles(items))")
        }
        _ = (item.target as? NSObject)?.perform(action, with: item)
    }

    let press = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    let bar = window.bar.menu(for: press)?.items ?? []
    context.check("a right click beside the tabs offers to split", titles(bar) == [
        "Split in Two", "Split in Three", "No Split", "", "New File…", "Open Folder…", "Open in New Window",
    ], "\(titles(bar))")
    let folders = titles(bar.last?.submenu?.items ?? [])
    context.check("and other folders for a new window", folders == ["docs", "", "Choose Folder…"], "\(folders)")

    choose("Split in Two", in: bar)
    guard window.panes.panes.count == 2 else { return context.check("there are two panes", false) }
    let second = window.panes.panes[1]
    let isSideBySide = second.window === window.window && window.content.frame.maxX < second.content.frame.minX + 1
        && abs(window.page.frame.width - second.page.frame.width) < 2 && second.page.frame.width > 400
    context.check("two pages of one width stand side by side", isSideBySide, "\(window.page.frame) \(second.page.frame)")
    context.check("the new pane is empty and in use", desk.tabs(second) == [] && window.panes.focused === second)
    context.check("the sidebar stays", window.container.mode.sidebar == .docked(240), "\(window.container.mode)")

    // Text that is not saved goes with its tab.
    await desk.type("typed ", in: window)
    let text = await desk.text("docs/guides/setup.md", in: window)
    choose("Move to Right Pane", in: window.menuItems(for: window.bar.strip.items.last))
    let hasMoved = await desk.until { second.fileInPage == setup }
    let moved = await desk.text("docs/guides/setup.md", in: second)
    context.check("a tab moves to the other pane with its text", hasMoved && moved == text && text.contains("typed ")
        && desk.tabs(second) == ["setup.md*"] && desk.tabs(window).count == 2, "\(desk.tabs(window)) \(desk.tabs(second)) \(moved)")
    let both = await desk.until { window.fileInPage != nil && second.fileInPage != nil }
    context.check("two files are in sight at once", both && !window.web.isHidden && !second.web.isHidden)

    window.sidebar(window.sidebar, open: ports, isText: true, permanent: true)
    let inSecond = await desk.until { second.fileInPage == ports }
    context.check("the sidebar opens files in the pane in use", inSecond, "\(desk.tabs(second))")
    context.check("commands go there, too", window.window?.delegate === second)
    window.panes.focus(at: window.bar.convert(NSPoint(x: 300, y: 20), to: nil))
    context.check("a press on the other tabs makes that pane the one in use",
                  window.panes.focused === window && window.window?.delegate === window && window.sidebar.tree.activeFile == window.activeFile)

    choose("Move to New Pane", in: second.menuItems(for: second.bar.strip.items.first))
    guard window.panes.panes.count == 3 else { return context.check("there are three panes", false) }
    let third = window.panes.panes[2]
    let inThird = await desk.until { third.fileInPage == setup && second.fileInPage == ports }
    context.check("a third pane takes a tab", inThird, "\(window.panes.panes.map(desk.tabs))")

    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    func drop(_ path: String, of pane: WindowController, on other: WindowController) -> Bool {
        pasteboard.clearContents()
        pasteboard.writeObjects([TabPayload.item(window: pane.id, desk.tab(path, in: pane)).pasteboardItem])
        let drag = TestDrag(pasteboard)
        return other.content.draggingEntered(drag) != [] && other.content.performDragOperation(drag)
    }
    let isTaken = drop("docs/notes.txt", of: window, on: second)
    context.check("a tab can be dropped on another page", isTaken && desk.tabs(second) == ["ports.md", "notes.txt*"]
        && window.panes.focused === second && !second.web.registeredDraggedTypes.contains(TabPayload.type), "\(desk.tabs(second))")
    context.check("but not on its own", !drop("docs/notes.txt", of: second, on: second))
    _ = await desk.until { second.fileInPage == desk.file("docs/notes.txt") }
    context.check("and back", drop("docs/notes.txt", of: second, on: window) && desk.tabs(window).count == 2)
    _ = await desk.until { window.fileInPage == desk.file("docs/notes.txt") && second.fileInPage == ports }

    try await Task.sleep(for: .milliseconds(400))
    let pictures = context.supportDirectory.appending(path: "pictures")
    try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
    try await desk.picture(window).representation(using: .png, properties: [:])?.write(to: pictures.appending(path: "panes.png"))

    desk.app.openFolder(desk.work, in: third.id)
    context.check("a pane changes its folder alone",
                  window.panes.panes.map(\.currentFolder) == [desk.docs, desk.docs, desk.work])
    desk.app.openFolder(desk.docs, in: third.id)

    choose("No Split", in: window.menuItems(for: nil))
    let isOne = await desk.until { window.panes.panes.count == 1 && desk.app.windows.count == 1 }
    let kept = await desk.text("docs/guides/setup.md", in: window)
    context.check("without the split all tabs are in one pane", isOne && desk.tabs(window).count == 4, "\(desk.tabs(window))")
    context.check("and the text is still there", kept == text && desk.documents.unsaved() == [setup], kept)

    desk.app.split(window.id, into: 2)
    desk.answers = [.cancel, .discard]
    _ = desk.takeQuestions()
    let isClosed = await desk.app.closeWindow(window.id)
    context.check("Cancel keeps both panes", !isClosed && window.panes.panes.count == 2 && desk.tabs(window).count == 4)
    let isGone = await desk.app.closeWindow(window.id)
    context.check("a split window closes with one question", isGone && desk.app.windows.isEmpty && desk.takeQuestions().count == 2)
}

/// The windows of one run come back in the next.
@MainActor func checkRelaunch(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let store = SessionStore(directory: desk.file("support").url)
    let recovery = RecoveryStore(directory: desk.file("recovery").url)
    func start() -> AppController {
        let app = AppController(session: store.load(), documents: DocumentController(recovery: recovery), outside: desk.app.outside, store: store)
        app.showWindows()
        return app
    }
    func names(_ window: WindowController?) -> [String] {
        window?.strip?.items.map { $0.files.map(\.url.lastPathComponent).joined(separator: "+") } ?? ["no window"]
    }
    let readme = desk.file("docs/README.md"), notes = desk.file("docs/notes.txt"), setup = desk.file("docs/guides/setup.md")
    let ports = desk.file("docs/guides/ports.md"), plan = desk.file("work/plan.md")

    let old = start()
    context.check("the first start has no windows", old.windows.isEmpty && old.start != nil)
    let leftID = old.newWindow(folder: desk.docs, frame: NSRect(x: 70, y: 80, width: 1150, height: 640))
    guard let left = old.windows[leftID] else { return context.check("a window opens", false) }
    old.closeStart()
    for file in [readme, setup, ports] { old.open(file, permanent: true, in: left.id) }
    old.changeTabs(left.id) { strip in
        if let onto = strip.items.first(where: { $0.files == [readme] })?.id { strip.pile(file: setup, onto: onto) }
        strip.select(file: ports)
    }
    old.split(left.id, into: 3)
    let middle = left.panes.panes[1], right = left.panes.panes[2]
    old.open(notes, permanent: true, in: right.id)
    let workID = old.newWindow(folder: desk.work)
    guard let work = old.windows[workID] else { return context.check("another window opens", false) }
    old.open(plan, permanent: true, in: workID)
    _ = await desk.until { left.fileInPage == ports && right.fileInPage == notes && work.fileInPage == plan }
    left.setMode(.preview)
    _ = await desk.until { left.mode(of: ports) == .preview }
    middle.panes.focus(middle)
    let mayQuit = await old.mayQuit()
    old.save(now: true)
    let ids = [left.id, middle.id, right.id], frame = left.window?.frame
    // This is the next run already, for all that is on the disk.
    let new = start()
    // Closed, it writes nothing any more.
    for id in Array(old.windows.keys) { await old.closeWindow(id) }
    let first = new.windows[ids[0]]
    context.check("all windows come back", mayQuit && new.windows.count == 4 && new.windows[workID]?.currentFolder == desk.work
        && names(new.windows[workID]) == ["plan.md"], "\(new.windows.count)")
    context.check("with their panes, in the same order", first?.panes.panes.map(\.id) == ids && new.windows[workID]?.panes.panes.count == 1)
    context.check("their tabs and piles", ids.map { names(new.windows[$0]) } == [["README.md+setup.md", "ports.md"], [], ["notes.txt"]],
                  "\(ids.map { names(new.windows[$0]) })")
    context.check("their views", first?.mode(of: ports) == .preview && first?.activeFile == ports)
    context.check("their place", first?.window?.frame == frame, "\(first?.window?.frame ?? .zero) \(frame ?? .zero)")
    context.check("and the pane in use", first?.panes.focused?.id == ids[1])
    let isRead = await desk.until { first?.fileInPage == ports && new.windows[ids[2]]?.fileInPage == notes }
    context.check("the files are open again", isRead)

    await new.closeWindow(ids[0])
    new.save(now: true)
    context.check("a closed window stays away", store.load().windows.map(\.id) == [workID])
    await new.closeWindow(workID)
    new.save(now: true)
    context.check("but the last one, which ends the app, comes back", store.load().windows.map(\.id) == [workID] && new.windows.isEmpty)

    // A folder that is gone.
    try FileManager.default.removeItem(at: desk.work.url)
    let store2 = SessionStore(directory: desk.file("support").url)
    let last = AppController(session: store2.load(), documents: DocumentController(recovery: recovery), outside: desk.app.outside)
    last.showWindows()
    let gone = last.windows.values.first
    let isSaid = await desk.until { gone?.page.message.isHidden == false }
    context.check("a window whose folder is gone still opens and says that the file is", isSaid && gone?.fileInPage == nil)
    for id in Array(last.windows.keys) { await last.closeWindow(id) }
    for app in [old, new, last] { app.closeStart() }
    relaunched += [old, new, last]
}

/// Their pages count on them until the suite ends.
@MainActor private var relaunched: [AppController] = []
