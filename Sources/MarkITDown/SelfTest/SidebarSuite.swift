import AppKit
import MarkITDownCore
import Synchronization

extension SelfTestSuite {
    /// The sidebar, its folder tree and the folder menu, beside a plain view in place of the page.
    static let sidebar = SelfTestSuite(name: "sidebar") { context in
        let place = try TestFolders(in: context.supportDirectory)
        defer { place.remove() }
        let test = TestSidebar(place)
        defer { test.window.close() }

        try await checkLayout(context, test)
        try await checkTree(context, test)
        try await checkSlowAndUnreadable(context, test)
        try await checkRefresh(context, test)
        try await checkPinnedParents(context, test)
        try await checkFolderMenu(context, test)
        try await checkDrop(context, test)
        try await checkLargeFolder(context, test)
        try await savePictures(context, test)
        context.check("never took the keyboard", !NSApp.isActive && !test.window.isKeyWindow)
    }
}

/// Everything in it is made here, and removed here one by one.
private struct TestFolders {
    let base: URL, docs: URL, work: URL, home: URL, large: URL
    static let largeCount = 20_000

    init(in support: URL) throws {
        base = FileID(support).url.appending(path: "folders", directoryHint: .isDirectory)
        docs = base.appending(path: "docs", directoryHint: .isDirectory)
        work = base.appending(path: "Work/notes", directoryHint: .isDirectory)
        home = base.appending(path: "Home/notes", directoryHint: .isDirectory)
        large = base.appending(path: "large", directoryHint: .isDirectory)
        // From a run that was stopped, when the caller names the folder.
        remove()
        for folder in [docs.appending(path: "guides/advanced/deep"), docs.appending(path: "images"),
                       docs.appending(path: "slow"), docs.appending(path: "locked"), work, home, large] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for path in ["guides/advanced/deep/bottom.md", "guides/advanced/tuning.md", "guides/docker.md",
                     "guides/setup.md", "slow/late.md", "README.md", "changelog.txt", "photo.png",
                     "A very long file name that can never fit in a sidebar as narrow as this one.md"] {
            try write(docs.appending(path: path))
        }
        try write(work.appending(path: "plan.md"))
        // Back to the open folder, which is inside the test's own folder.
        try FileManager.default.createSymbolicLink(
            at: docs.appending(path: "guides/round"), withDestinationURL: docs)
        for number in 0..<Self.largeCount {
            let file = open(large.path + "/file \(number).md", O_CREAT | O_WRONLY, 0o644)
            guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
            close(file)
        }
    }

    func write(_ file: URL) throws { try Data("# Text\n".utf8).write(to: file) }

    /// `removeItem` removes a link itself, never what it leads to.
    func remove() { try? FileManager.default.removeItem(at: base) }
}

/// Lists for real, but holds back "slow" until told and fails for "locked".
private final class TestLister: Sendable {
    private let isHeld = Mutex(false)
    private let released = DispatchSemaphore(value: 0)
    private let calls = Mutex<[String]>([])

    var listed: [String] { calls.withLock { $0 } }
    func forget() { calls.withLock { $0 = [] } }
    func hold() { isHeld.withLock { $0 = true } }
    func release() {
        isHeld.withLock { $0 = false }
        released.signal()
    }

    func children(_ folder: URL, _ options: ListingOptions) throws -> [FileNode] {
        calls.withLock { $0.append(folder.lastPathComponent) }
        if folder.lastPathComponent == "slow", isHeld.withLock({ $0 }) { released.wait() }
        if folder.lastPathComponent == "locked" { throw CocoaError(.fileReadNoPermission) }
        return try FolderLister.children(of: folder, options)
    }
}

/// AppKit's lists ignore a first click in a window that could take the keyboard but doesn't have it.
private final class KeylessWindow: NSWindow {
    override var canBecomeKey: Bool { false }
}

/// The window, and in place of the wiring a delegate that notes what it is told and keeps the lists.
@MainActor private final class TestSidebar: SidebarDelegate {
    let place: TestFolders
    let lister = TestLister()
    let sidebar: SidebarView
    let page = NSBox()
    let container: SidebarContainer
    let window: NSWindow
    var events: [String] = []
    var modes: [LayoutMode] = []

    var tree: FolderTreeView { sidebar.tree }
    var outline: TreeOutlineView { sidebar.tree.outline }
    var menu: FolderMenu { sidebar.folderMenu }

    init(_ place: TestFolders) {
        self.place = place
        let docs = FileID(place.docs), gone = FileID(place.base.appending(path: "gone"))
        let folders = FolderList(current: docs, favorites: [FileID(place.work)],
                                 recents: [docs, FileID(place.home), gone], unsaved: [FileID(place.home)])
        sidebar = SidebarView(folders: folders, tree: FolderTreeView(lister: lister.children))
        page.boxType = .custom
        page.borderWidth = 0
        page.fillColor = .textBackgroundColor
        page.titlePosition = .noTitle
        container = SidebarContainer(sidebar: sidebar, content: page)
        window = KeylessWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        window.contentMinSize = LayoutMode.smallestWindow
        sidebar.delegate = self
        container.onModeChange = { [unowned self] in modes.append($0) }
        container.onSidebarChange = { [unowned self] in events.append("width \(Int($0)) \($1.map(String.init) ?? "nil")") }
        resize(1200, 700)
        window.orderFrontRegardless()
    }

    func resize(_ width: CGFloat, _ height: CGFloat) { window.setContentSize(NSSize(width: width, height: height)) }

    func takeEvents() -> [String] {
        defer { events = [] }
        return events
    }

    // MARK: Delegate

    private func short(_ id: FileID) -> String {
        id.path.replacing(place.base.path + "/", with: "", maxReplacements: 1)
    }

    func sidebar(_ sidebar: SidebarView, open file: FileID, isText: Bool, permanent: Bool) {
        events.append("open \(short(file)) \(isText ? "" : "elsewhere ")\(permanent ? "permanent" : "temporary")")
        tree.activeFile = file
    }

    func sidebar(_ sidebar: SidebarView, didSetExpanded folder: FileID, _ isExpanded: Bool) {
        events.append("\(isExpanded ? "expand" : "collapse") \(short(folder))")
    }

    func sidebar(_ sidebar: SidebarView, choose folder: FileID, inNewWindow: Bool) {
        events.append("choose \(short(folder))\(inNewWindow ? " new window" : "")")
    }

    func sidebar(_ sidebar: SidebarView, setFavorite folder: FileID, _ isFavorite: Bool) {
        events.append("\(isFavorite ? "star" : "unstar") \(short(folder))")
        sidebar.folders.favorites.removeAll { $0 == folder }
        if isFavorite { sidebar.folders.favorites.append(folder) }
        else if !sidebar.folders.recents.contains(folder) { sidebar.folders.recents.append(folder) }
    }

    func sidebar(_ sidebar: SidebarView, forget folder: FileID) {
        events.append("forget \(short(folder))")
        sidebar.folders.favorites.removeAll { $0 == folder }
        sidebar.folders.recents.removeAll { $0 == folder }
    }

    func sidebar(_ sidebar: SidebarView, rename folder: FileID) { events.append("rename \(short(folder))") }
    func sidebar(_ sidebar: SidebarView, locate folder: FileID) { events.append("locate \(short(folder))") }
    func sidebar(_ sidebar: SidebarView, newFileIn folder: FileID?) {}
    func sidebarOpenFolder(_ sidebar: SidebarView, inNewWindow: Bool) {
        events.append("open folder\(inNewWindow ? " new window" : "")")
    }

    // MARK: Input

    /// A click where the view is, on whatever is on top there. Given to that view and not to the window, which would
    /// try to become the key one.
    func click(_ view: NSView, _ rect: NSRect? = nil, count: Int = 1, _ flags: NSEvent.ModifierFlags = []) {
        let rect = view.convert(rect ?? view.bounds, to: nil)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        // AppKit's controls wait for the button to come up before they return.
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        container.hitTest(container.superview!.convert(point, from: nil))?.mouseDown(with: event(.leftMouseDown))
        while NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
    }

    func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    func press(_ code: UInt16, _ characters: String) { window.firstResponder?.keyDown(with: key(code, characters)) }

    func down() { press(125, "\u{F701}") }
    func up() { press(126, "\u{F700}") }
    func enter() { press(36, "\r") }
    func escape() { press(53, "\u{1B}") }

    func type(_ text: String) {
        (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    // MARK: The tree

    var rows: [TreeRow] { (0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? TreeRow } }
    var names: [String] { rows.map(\.name) }
    func index(_ name: String) -> Int { names.firstIndex(of: name) ?? -1 }
    func row(_ name: String) -> TreeRow? { rows.first { $0.name == name } }

    func clickRow(_ name: String, count: Int = 1) { click(outline, outline.rect(ofRow: index(name)), count: count) }

    func isVisible(_ name: String) -> Bool {
        var visible = outline.visibleRect
        if !tree.pinned.isHidden {
            visible.origin.y += PinnedParents.height
            visible.size.height -= PinnedParents.height
        }
        return index(name) >= 0 && visible.contains(outline.rect(ofRow: index(name)).insetBy(dx: 0, dy: 1))
    }

    func show(_ folder: URL, expanded: [String] = []) async throws {
        tree.activeFile = nil
        tree.show(FileID(folder), expanded: Set(expanded.map { FileID(folder.appending(path: $0)).path }))
    }
}

/// False when it did not come true in time.
@MainActor private func wait(_ seconds: Double = 8, until condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@MainActor private func checkLayout(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let container = test.container, sidebar = test.sidebar, page = test.page
    test.tree.show(FileID(test.place.docs))
    _ = try await wait { test.index("README.md") >= 0 }
    context.check("1200 px docks the sidebar, 240 px wide",
                  !sidebar.isHidden && sidebar.frame.width == 240 && page.frame == NSRect(x: 240, y: 0, width: 960, height: 700),
                  "\(sidebar.frame) \(page.frame)")

    test.resize(600, 700)
    context.check("600 px hides it at once", sidebar.isHidden && page.frame == container.bounds)
    context.check("the page is told its margin", test.modes.last?.margin == 24, "\(test.modes)")

    container.reducesMotion = { false }
    container.toggleSidebar()
    context.check("⌃⌘S slides it over the page", !sidebar.isHidden && sidebar.frame.minX == 0 && page.frame == container.bounds
                  && sidebar.layer?.animation(forKey: "slide") != nil)
    context.check("it lies on top", container.hitTest(NSPoint(x: 100, y: 5))?.isDescendant(of: sidebar) == true)

    // Without the slide only the wait for a second click keeps the sidebar there.
    container.reducesMotion = { true }
    test.clickRow("README.md")
    context.check("a click opens the file for now", test.takeEvents() == ["open docs/README.md temporary"])
    context.check("and closes the sidebar", container.mode.sidebar == .hidden)
    test.clickRow("README.md", count: 2)
    context.check("the second click of two still counts", test.takeEvents() == ["open docs/README.md permanent"])
    context.check("and the sidebar is gone", sidebar.isHidden)
    container.reducesMotion = { false }

    container.toggleSidebar()
    test.clickRow("changelog.txt")
    context.check("it goes by itself after one click", try await wait { sidebar.isHidden })
    container.toggleSidebar()
    test.click(page, NSRect(x: 500, y: 300, width: 2, height: 2))
    context.check("a click beside it closes it", container.mode.sidebar == .hidden)
    container.toggleSidebar()
    context.check("back while it leaves: it stays", !sidebar.isHidden)
    test.escape()
    context.check("Escape closes it", container.mode.sidebar == .hidden)
    context.check("the tree gives the keyboard up", test.window.firstResponder !== test.outline)
    _ = try await wait { sidebar.isHidden }

    container.reducesMotion = { true }
    container.toggleSidebar()
    context.check("Reduce Motion: it appears without sliding",
                  !sidebar.isHidden && sidebar.layer?.animation(forKey: "slide") == nil)
    container.toggleSidebar()
    context.check("and is gone at once", sidebar.isHidden)

    container.toggleSidebar()
    test.resize(1200, 700)
    context.check("back at 1200 px it is docked", container.mode.sidebar == .docked(240) && !sidebar.isHidden
                  && page.frame.minX == 240)
    test.resize(600, 700)
    context.check("and hidden again at 600 px, though it was over the page before", sidebar.isHidden)
    test.resize(1200, 700)

    _ = test.takeEvents()
    container.toggleSidebar()
    context.check("the owner hides it", sidebar.isHidden && page.frame.minX == 0 && test.takeEvents() == ["width 240 true"])
    test.resize(600, 700)
    test.resize(1200, 700)
    context.check("which lasts", sidebar.isHidden)
    container.toggleSidebar()
    context.check("until shown again", !sidebar.isHidden && test.takeEvents() == ["width 240 false"])

    // The edge, 4 px either side of the border.
    func drag(to x: CGFloat) {
        let y: CGFloat = 200
        let edge = container.hitTest(NSPoint(x: sidebar.frame.width + 2, y: y))
        func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                               windowNumber: test.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        edge?.mouseDown(with: event(.leftMouseDown, sidebar.frame.width))
        edge?.mouseDragged(with: event(.leftMouseDragged, (sidebar.frame.width + x) / 2))
        edge?.mouseDragged(with: event(.leftMouseDragged, x))
        edge?.mouseUp(with: event(.leftMouseUp, x))
    }
    var widths: [CGFloat] = []
    for x: CGFloat in [300, 900, 20] {
        drag(to: x)
        widths.append(sidebar.frame.width)
        if page.frame.minX != sidebar.frame.width { widths.append(-1) }
    }
    context.check("the edge can be dragged from 180 to 400", widths == [300, 400, 180], "\(widths)")
    let told = test.takeEvents()
    context.check("the new width is told once for each drag", told == ["width 300 false", "width 400 false", "width 180 false"], "\(told)")
    container.sidebarWidth = 240

    test.resize(420, 320)
    container.toggleSidebar()
    container.toggleFolderMenu()
    context.check("at 420 × 320 everything is inside the window",
                  container.bounds.contains(sidebar.frame) && container.bounds.contains(test.menu.frame)
                  && test.menu.openFolder.frame.maxY <= test.menu.bounds.maxY && sidebar.frame.width <= 340,
                  "\(sidebar.frame) \(test.menu.frame)")
    container.toggleFolderMenu()
    container.sidebarWidth = 400
    context.check("a wide sidebar leaves some page to click on", sidebar.frame.width == 340)
    container.sidebarWidth = 240
    container.toggleSidebar()
    test.resize(1200, 700)
}

@MainActor private func checkTree(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let tree = test.tree
    try await test.show(test.place.docs)
    _ = try await wait { test.index("README.md") >= 0 }
    let long = "A very long file name that can never fit in a sidebar as narrow as this one.md"
    context.check("folders first, then files", test.names == ["guides", "images", "locked", "slow", long, "changelog.txt", "README.md"], "\(test.names)")
    context.check("nothing below is listed yet", test.row("guides")?.children == nil)

    _ = test.takeEvents()
    test.clickRow("guides")
    context.check("a click on a folder opens it", try await wait { test.index("setup.md") >= 0 })
    context.check("and tells so", test.takeEvents() == ["expand docs/guides"])
    context.check("a link back to a parent is marked", test.row("round").map { !$0.canOpen && $0.message != nil } == true)
    test.clickRow("round")
    context.check("and never opens", test.takeEvents() == [] && test.row("round")?.children == nil)

    test.clickRow("setup.md")
    test.clickRow("setup.md", count: 2)
    context.check("one click opens for now, two for good",
                  test.events == ["open docs/guides/setup.md temporary", "open docs/guides/setup.md permanent"], "\(test.events)")
    let rowView = test.outline.rowView(atRow: test.index("setup.md"), makeIfNecessary: true) as? TreeRowView
    context.check("the active file is highlighted", rowView?.isActive == true)

    _ = test.takeEvents()
    test.window.makeFirstResponder(test.outline)
    test.up()
    test.enter()
    context.check("arrows and Return", test.takeEvents() == ["open docs/guides/docker.md permanent"])
    context.check("the highlight moved", rowView?.isActive == false)

    tree.setOptions(ListingOptions(allFiles: true))
    _ = try await wait { test.index("photo.png") >= 0 }
    test.clickRow("photo.png")
    context.check("a click only selects what is no text",
                  test.takeEvents() == [] && test.outline.selectedRow == test.index("photo.png"))
    test.clickRow("photo.png", count: 2)
    test.enter()
    context.check("two clicks and Return open it, once each",
                  test.events == Array(repeating: "open docs/photo.png elsewhere permanent", count: 2), "\(test.events)")
    tree.setOptions(ListingOptions())
    _ = try await wait { test.index("photo.png") < 0 }
    _ = test.takeEvents()

    test.clickRow("guides")
    context.check("a second click closes the folder", test.index("setup.md") < 0 && test.takeEvents() == ["collapse docs/guides"])

    test.lister.forget()
    tree.activeFile = FileID(test.place.docs.appending(path: "guides/advanced/deep/bottom.md"))
    context.check("the active file's parents open by themselves", try await wait { test.isVisible("bottom.md") }, "\(test.names)")
    context.check("each told", test.takeEvents() == ["expand docs/guides", "expand docs/guides/advanced", "expand docs/guides/advanced/deep"])
    context.check("and nothing else was listed", Set(test.lister.listed) == ["guides", "advanced", "deep"], "\(test.lister.listed)")

    try await test.show(test.place.docs, expanded: ["guides", "guides/advanced", "gone"])
    context.check("saved open folders are open again", try await wait { test.index("tuning.md") >= 0 })
    context.check("which is no news", test.takeEvents() == [])
}

@MainActor private func checkSlowAndUnreadable(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    try await test.show(test.place.docs)
    _ = try await wait { test.index("slow") >= 0 }
    test.lister.hold()
    _ = test.takeEvents()
    weak let late = test.row("slow")
    test.clickRow("slow")
    context.check("a slow folder says so", try await wait { test.row("slow")?.message == "Loading…" })
    test.clickRow("locked")
    context.check("an unreadable folder says so, and is not held up", try await wait { test.row("locked")?.message == "Can’t be opened" })

    test.tree.show(FileID(test.place.work))
    context.check("nor is another folder", try await wait { test.names == ["plan.md"] })
    test.lister.release()
    // Only the listing still holds on to its row, until the answer was dealt with.
    context.check("its answer comes late", try await wait { late == nil })
    context.check("and is dropped", test.names == ["plan.md"] && test.takeEvents() == ["expand docs/slow", "expand docs/locked"], "\(test.names)")
}

@MainActor private func checkRefresh(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    // Many files, so that there is something to scroll.
    let folder = test.place.base.appending(path: "changing", directoryHint: .isDirectory)
    for name in ["a", "z"] {
        try FileManager.default.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
        for number in 1...60 { try test.place.write(folder.appending(path: "\(name)/\(name)\(number).md")) }
    }
    test.resize(1200, 400)
    try await test.show(folder, expanded: ["a", "z"])
    _ = try await wait { test.outline.numberOfRows == 122 }
    let outline = test.outline
    outline.scrollRowToVisible(test.index("z40.md"))
    outline.selectRowIndexes([test.index("z35.md")], byExtendingSelection: false)
    func distance() -> CGFloat { outline.rect(ofRow: test.index("z35.md")).minY - outline.visibleRect.minY }
    let before = distance()
    _ = test.takeEvents()

    try test.place.write(folder.appending(path: "a/a0.md"))
    try FileManager.default.removeItem(at: folder.appending(path: "z/z50.md"))
    test.tree.refresh()
    context.check("a refresh shows what is new and drops what is gone",
                  try await wait { test.index("a0.md") >= 0 && test.index("z50.md") < 0 })
    context.check("the place stays", abs(distance() - before) < 1, "\(before) \(distance())")
    context.check("the selection stays", (outline.item(atRow: outline.selectedRow) as? TreeRow)?.name == "z35.md")
    context.check("the open folders stay, silently", outline.numberOfRows == 122 && test.takeEvents() == [], "\(outline.numberOfRows)")

    try test.place.write(folder.appending(path: ".hidden.md"))
    test.tree.setOptions(ListingOptions(hidden: true))
    context.check("other options list again", try await wait { test.index(".hidden.md") >= 0 })
    test.tree.setOptions(ListingOptions())
    context.check("and back", try await wait { test.index(".hidden.md") < 0 })

    try test.place.write(folder.appending(path: "a/new.md"))
    test.tree.activeFile = FileID(folder.appending(path: "a/new.md"))
    context.check("a file newer than the list is found", try await wait { test.isVisible("new.md") })
    test.resize(1200, 700)
}

@MainActor private func checkPinnedParents(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let folder = test.place.base.appending(path: "pinned", directoryHint: .isDirectory)
    let inner = folder.appending(path: "outer/inner", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    for number in 1...60 { try test.place.write(inner.appending(path: "\(number).md")) }
    for number in 1...60 { try test.place.write(folder.appending(path: "\(number).txt")) }
    test.resize(1200, 400)
    try await test.show(folder, expanded: ["outer", "outer/inner"])
    _ = try await wait { test.outline.numberOfRows == 122 }
    let pinned = test.tree.pinned
    context.check("nothing is pinned at the top", pinned.isHidden)
    test.outline.scroll(NSPoint(x: 0, y: 30 * 26))
    context.check("parents stay in view", !pinned.isHidden && pinned.title == "outer › inner", pinned.title)
    let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -52, wheel2: 0, wheel3: 0)
        .flatMap(NSEvent.init(cgEvent:))!
    pinned.hitTest(NSPoint(x: pinned.frame.midX, y: pinned.frame.midY))?.scrollWheel(with: wheel)
    context.check("the wheel works on the strip", try await wait { test.outline.visibleRect.minY > 30 * 26 })
    pinned.performClick()
    context.check("a click goes to the parent", test.isVisible("inner"))
    test.outline.scroll(NSPoint(x: 0, y: 100 * 26))
    context.check("none for files of the folder itself", pinned.isHidden)

    // Going up with the keyboard, the selected row never ends up below the strip.
    test.outline.scroll(NSPoint(x: 0, y: 30 * 26))
    test.window.makeFirstResponder(test.outline)
    test.outline.selectRowIndexes([32], byExtendingSelection: false)
    for _ in 1...6 { test.up() }
    context.check("the strip hides no selected row", test.outline.selectedRow == 26 && test.isVisible(test.names[26]),
                  "\(test.outline.selectedRow)")
    test.resize(1200, 700)
}

@MainActor private func checkFolderMenu(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let menu = test.menu, base = test.place.base
    _ = test.takeEvents()
    func open() async throws {
        if !test.container.showsFolderMenu { test.sidebar.folderButton.performClick(nil) }
        _ = try await wait { !menu.missing.isEmpty || test.sidebar.folders.recents.count != 3 }
    }
    func cell(_ folder: URL) -> FolderCellView? {
        test.window.displayIfNeeded()
        return (0..<menu.table.numberOfRows).lazy
            .compactMap { menu.table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? FolderCellView }
            .first { $0.toolTip?.hasPrefix(FileID(folder).path) == true }
    }
    func texts(_ folder: URL) -> [String] {
        cell(folder)?.subviews.compactMap { ($0 as? NSTextField)?.isHidden == false ? ($0 as? NSTextField)?.stringValue : nil }
            .filter { !$0.isEmpty } ?? []
    }

    test.click(test.sidebar.folderButton)
    context.check("the folder's name opens the menu", test.container.showsFolderMenu)
    context.check("the button shows the name", test.sidebar.folderButton.title == "docs")
    context.check("typing goes to the filter", (test.window.firstResponder as? NSTextView)?.delegate === menu.field)
    context.check("saved folders, then recent ones",
                  menu.shownFolders.map(\.path) == ["Work/notes", "docs", "Home/notes", "gone"].map { base.path + "/" + $0 },
                  "\(menu.shownFolders)")
    context.check("the same name shows its parent, and unsaved files a dot",
                  texts(test.place.work) == ["notes", "Work"] && texts(test.place.home) == ["notes", "Home", "•"]
                  && texts(test.place.docs) == ["docs"], "\(texts(test.place.home))")
    let gone = base.appending(path: "gone")
    context.check("a folder that no longer exists is found out", try await wait { menu.missing == [FileID(gone)] })
    context.check("and offers its removal", cell(gone)?.button.accessibilityLabel() == "Remove gone from the list")

    context.check("the first other folder is highlighted", menu.highlighted == FileID(test.place.work))
    test.down()
    test.down()
    context.check("arrows move", menu.highlighted == FileID(test.place.home))
    test.enter()
    context.check("Return switches", test.takeEvents() == ["choose Home/notes"] && !test.container.showsFolderMenu)

    try await open()
    test.up()
    context.check("up from the first goes to Open Folder…", menu.highlighted == nil && menu.openFolder.isHighlighted)
    test.enter()
    context.check("which asks for a folder", test.takeEvents() == ["open folder"])

    try await open()
    test.type("HÔMe")
    context.check("typing filters, accents and case aside", menu.shownFolders == [FileID(test.place.home)], "\(menu.shownFolders)")
    context.check("⌘-Return opens a new window",
                  test.window.performKeyEquivalent(with: test.key(36, "\r", .command)) && test.takeEvents() == ["choose Home/notes new window"])
    context.check("⌘-Return means nothing without the menu",
                  !test.window.performKeyEquivalent(with: test.key(36, "\r", .command)) && test.takeEvents() == [])

    try await open()
    context.check("the filter starts empty", menu.shownFolders.count == 4)
    test.type("nothing like it")
    context.check("no match leaves Open Folder…", menu.shownFolders.isEmpty && menu.openFolder.isHighlighted)
    test.escape()
    context.check("Escape closes the menu", !test.container.showsFolderMenu && test.takeEvents() == [])

    try await open()
    test.click(cell(test.place.home)!, NSRect(x: 40, y: 5, width: 20, height: 18), .command)
    context.check("⌘-click opens a new window", test.takeEvents() == ["choose Home/notes new window"])
    try await open()
    test.click(cell(test.place.docs)!, NSRect(x: 40, y: 5, width: 20, height: 18))
    context.check("a click switches", test.takeEvents() == ["choose docs"])

    try await open()
    test.click(cell(test.place.home)!.button)
    context.check("the star saves a folder", test.takeEvents() == ["star Home/notes"] && test.container.showsFolderMenu
                  && menu.shownFolders.prefix(2) == [FileID(test.place.work), FileID(test.place.home)], "\(menu.shownFolders)")
    test.click(cell(test.place.home)!.button)
    context.check("and removes it", test.takeEvents() == ["unstar Home/notes"]
                  && menu.shownFolders.first == FileID(test.place.work) && menu.shownFolders.count == 4)
    test.click(cell(gone)!, NSRect(x: 40, y: 5, width: 20, height: 18))
    context.check("a missing folder can't be chosen", test.takeEvents() == [] && test.container.showsFolderMenu)
    test.click(cell(gone)!.button)
    context.check("but removed", test.takeEvents() == ["forget gone"] && menu.shownFolders.count == 3)
    test.click(test.page, NSRect(x: 700, y: 300, width: 2, height: 2))
    context.check("a click elsewhere closes the menu", !test.container.showsFolderMenu)

    let folders = test.sidebar.folders
    test.sidebar.folders.favorites = [FileID(gone), FileID(test.place.work)]
    test.container.toggleFolderMenu()
    context.check("the highlight leaves a folder found missing",
                  try await wait { menu.missing == [FileID(gone)] } && menu.highlighted == FileID(test.place.work))
    test.escape()
    test.sidebar.folders = folders
    test.sidebar.folders.recents += (1...30).map { FileID(base.appending(path: "many \($0)")) }
    test.container.toggleFolderMenu()
    let listed = menu.table.enclosingScrollView!.frame.height
    context.check("the list scrolls after 10 rows", listed <= 10 * FolderMenu.rowHeight + 2 * 22 && listed >= 10 * FolderMenu.rowHeight
                  && menu.table.frame.height > listed, "\(listed)")
    for _ in 1...20 { test.down() }
    let place = menu.table.rect(ofRow: menu.table.selectedRow)
    context.check("arrows bring the row into view", menu.table.visibleRect.contains(place))
    test.escape()
    test.sidebar.folders = folders
}

@MainActor private func checkDrop(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let drag = TestDrag(pasteboard)
    func drop(_ items: [(NSPasteboard.PasteboardType, String)]) -> Bool {
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { type, value in
            let item = NSPasteboardItem()
            item.setString(value, forType: type)
            return item
        })
        return test.sidebar.draggingEntered(drag) != [] && test.sidebar.performDragOperation(drag)
    }
    _ = test.takeEvents()
    let refused = [
        drop([(.string, test.place.work.path)]), drop([(.fileURL, "https://example.com/folder")]),
        drop([(.fileURL, "file://elsewhere/folder")]), drop([(.URL, "https://example.com")]),
    ]
    context.check("only files of this Mac can be dropped", refused == [false, false, false, false], "\(refused)")
    context.check("a file is no folder", drop([(.fileURL, test.place.docs.appending(path: "README.md").absoluteString)]))
    context.check("a folder can be dropped", drop([
        (.fileURL, test.place.docs.appending(path: "README.md").absoluteString), (.fileURL, test.place.work.absoluteString),
    ]))
    context.check("the folder is told", try await wait { !test.events.isEmpty })
    context.check("alone", test.takeEvents() == ["choose Work/notes"])
}

@MainActor private func checkLargeFolder(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let count = TestFolders.largeCount, clock = ContinuousClock()
    /// How long it took, and the longest time in which the main thread did nothing else.
    func measure(_ change: () -> Void, until done: () -> Bool) async throws -> (total: Duration, blocked: Duration)? {
        let start = clock.now, deadline = start + .seconds(10)
        var last = start, blocked = Duration.zero
        change()
        while true {
            test.window.displayIfNeeded()
            let now = clock.now
            blocked = max(blocked, now - last)
            if done() { return (now - start, blocked) }
            if now > deadline { return nil }
            last = now
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func check(_ name: String, _ result: (total: Duration, blocked: Duration)?) {
        context.check(name, result.map { $0.blocked < .milliseconds(250) } == true,
                      result.map { "took \($0.total), blocked the window for \($0.blocked)" } ?? "never came")
    }
    test.tree.activeFile = nil
    check("\(count) files are listed", try await measure({ test.tree.show(FileID(test.place.large)) }, until: { test.outline.numberOfRows == count }))
    test.outline.scrollRowToVisible(count / 2)
    test.lister.forget()
    check("listing the same again", try await measure({ test.tree.refresh() }, until: { test.lister.listed == ["large"] && test.row(at: 0)?.parent?.isListing == false }))
    try test.place.write(test.place.large.appending(path: "a new one.md"))
    check("one more file", try await measure({ test.tree.refresh() }, until: { test.outline.numberOfRows == count + 1 }))
    let start = clock.now
    for step in 1...50 {
        test.outline.scroll(NSPoint(x: 0, y: CGFloat(step * count / 50 * 26 - 5000)))
        test.window.displayIfNeeded()
    }
    let each = (clock.now - start) / 50
    context.check("a jump while scrolling", each < .milliseconds(50), "\(each) each")
    let file = FileID(test.place.large.appending(path: "file 15000.md"))
    check("the active file is found", try await measure({ test.tree.activeFile = file }, until: { test.isVisible("file 15000.md") }))
}

private extension TestSidebar {
    func row(at index: Int) -> TreeRow? { outline.item(atRow: index) as? TreeRow }
}

/// Drawn by the views themselves; nothing on the screen is captured.
@MainActor private func savePictures(_ context: SelfTestContext, _ test: TestSidebar) async throws {
    let folder = context.supportDirectory.appending(path: "pictures")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await test.show(test.place.docs, expanded: ["guides", "guides/advanced"])
    _ = try await wait { test.index("tuning.md") >= 0 }
    test.tree.activeFile = FileID(test.place.docs.appending(path: "guides/setup.md"))
    test.container.reducesMotion = { true }
    test.sidebar.folders.recents.append(FileID(test.place.base.appending(path: "gone")))

    func save(_ name: String) throws {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            test.window.appearance = NSAppearance(named: appearance)
            test.window.displayIfNeeded()
            let view = test.container
            guard let image = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { throw CocoaError(.fileWriteUnknown) }
            image.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "sidebar-\(name)-\(look).png"))
        }
    }
    for (width, height) in [(1100, 600), (640, 600), (420, 320)] as [(CGFloat, CGFloat)] {
        test.resize(width, height)
        if test.sidebar.isHidden { test.container.toggleSidebar() }
        try save("\(Int(width))")
        test.container.toggleFolderMenu()
        _ = try await wait { !test.menu.missing.isEmpty }
        try save("\(Int(width))-menu")
        test.container.toggleFolderMenu()
        if width < LayoutMode.dockingWidth { test.container.toggleSidebar() }
    }
    test.resize(1100, 600)
    try await test.show(test.place.base.appending(path: "pinned"), expanded: ["outer", "outer/inner"])
    _ = try await wait { test.outline.numberOfRows == 122 }
    test.outline.scroll(NSPoint(x: 0, y: 30 * 26 + 10))
    try save("1100-scrolled")
    let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path).count
    context.check("pictures are drawn", saved == 14, "\(saved)")
}

/// A drag that carries only what lies on its pasteboard.
@MainActor final class TestDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { draggingPasteboard = pasteboard }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to point: NSPoint) {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
