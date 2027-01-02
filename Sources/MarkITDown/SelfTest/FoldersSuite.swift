import AppKit
import MarkITDownCore

extension SelfTestSuite {
    /// Panes with folders of their own, and the one sidebar that is for the pane in use.
    static let folders = SelfTestSuite(name: "folders") { context in
        let desk = try TestDesk(in: context.supportDirectory, name: "folders")
        // The app lives until it ends, and its pages count on that. Nothing here is removed.
        keptDesks.append(desk)
        try await checkPaneFolders(context, desk)
        let named = try TestDesk(in: context.supportDirectory, name: "folder-names")
        keptDesks.append(named)
        try await checkFolderNames(context, named)
        let saved = try TestDesk(in: context.supportDirectory, name: "saved-folders")
        keptDesks.append(saved)
        try await checkSavedFolders(context, saved)
        let changing = try TestDesk(in: context.supportDirectory, name: "changing")
        keptDesks.append(changing)
        try await checkPanesInChange(context, changing)
        for count in 2...PaneView.most {
            let closing = try TestDesk(in: context.supportDirectory, name: "closing-\(count)")
            keptDesks.append(closing)
            try await checkFirstPaneCloses(context, closing, of: count)
        }
        let joining = try TestDesk(in: context.supportDirectory, name: "joining")
        keptDesks.append(joining)
        try await checkPaneInUseAfterClose(context, joining)
    }
}

@MainActor private var keptDesks: [TestDesk] = []
@MainActor private var keptApps: [AppController] = []

@MainActor func checkPaneFolders(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    let guides = desk.file("docs/guides"), plan = desk.file("work/plan.md")
    desk.app.split(left.id, into: 2)
    guard left.panes.panes.count == 2 else { return context.check("there are two panes", false) }
    let right = left.panes.panes[1]

    desk.app.openFolder(desk.work, in: right.id)
    context.check("a pane changes its folder alone", left.currentFolder == desk.docs && right.currentFolder == desk.work,
                  "\(left.currentFolder?.path ?? "") \(right.currentFolder?.path ?? "")")

    left.panes.focus(left)
    left.panes.focus(right)
    context.check("the sidebar shows the folder of the pane in use",
                  left.sidebar.folders.current == desk.work && left.sidebar.tree === right.tree)

    left.sidebar(left.sidebar, open: plan, isText: true, permanent: true)
    let isOpen = await desk.until { right.fileInPage == plan }
    context.check("a file opens in its pane", isOpen && left.fileInPage == nil && desk.tabs(left) == [], "\(desk.tabs(left))")

    left.panes.focus(left)
    func row(_ folder: FileID) -> TreeRow? {
        let outline = left.tree.outline
        return (0..<outline.numberOfRows).lazy.compactMap { outline.item(atRow: $0) as? TreeRow }.first { $0.id == folder }
    }
    _ = await desk.until { row(guides) != nil }
    if let guidesRow = row(guides) { left.tree.outline.expandItem(guidesRow) }
    left.panes.focus(right)
    left.panes.focus(left)
    let isKept = desk.app.state(left.id)?.workspaces[desk.docs]?.expanded.contains(guides.path) == true
    context.check("open branches stay with their pane", left.sidebar.tree === left.tree && isKept
        && left.tree.expanded.contains(guides.path) && !right.tree.expanded.contains(guides.path),
        "\(left.tree.expanded) \(right.tree.expanded)")

    left.panes.focus(right)
    left.sidebar(left.sidebar, choose: guides, inNewWindow: false)
    context.check("the folder menu is for the pane in use", left.currentFolder == desk.docs
        && right.currentFolder == guides && left.sidebar.folders.current == guides)

    desk.app.split(right.id, into: 3)
    guard left.panes.panes.count == 3 else { return context.check("there are three panes", false) }
    let third = left.panes.panes[2]
    context.check("a new pane starts where it came from", third.currentFolder == guides, third.currentFolder?.path ?? "")

    // The first pane never had the folder of the text, and the one that goes shows another by then.
    left.panes.focus(right)
    desk.app.openFolder(desk.work, in: right.id)
    _ = await desk.until { right.fileInPage == plan }
    await desk.type("typed ", in: right)
    desk.app.openFolder(guides, in: right.id)
    _ = desk.takeQuestions()
    await desk.app.join(right.id)
    let isBack = left.panes.panes.map(\.id) == [left.id, third.id] && left.panes.focused === left
        && left.sidebar.tree === left.tree && left.sidebar.folders.current == desk.work
    // It had nothing to show, so it went to where the tabs are.
    _ = await desk.until { left.fileInPage == plan }
    let text = await desk.text("work/plan.md", in: left)
    context.check("a closed pane leaves its tabs and its text",
                  isBack && text.contains("typed ") && desk.takeQuestions().isEmpty, "\(isBack) \(text)")

    _ = await desk.app.save([plan])
    let store = SessionStore(directory: desk.file("support").url)
    try store.save(desk.app.session)
    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
    let recovery = RecoveryStore(directory: desk.file("recovery").url)
    let next = AppController(session: store.load(), documents: DocumentController(recovery: recovery), outside: desk.app.outside)
    next.showWindows()
    keptApps.append(next)
    let panes = next.windows[left.id]?.panes.panes ?? []
    context.check("each pane comes back with its folder",
                  panes.map(\.id) == [left.id, third.id] && panes.map(\.currentFolder) == [desk.work, guides],
                  "\(panes.map { $0.currentFolder?.path ?? "" })")
    for id in Array(next.windows.keys) { await next.closeWindow(id) }
    next.closeStart()
}

/// The folder's name in the header of each pane of a split, as a button that changes it.
@MainActor func checkFolderNames(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    let header = left.page.header
    await desk.open("docs/README.md", in: left)
    context.check("without a split there is no name", header.folderName == nil && !header.isHidden && header.folder.isHidden)
    let alone = header.contents.frame

    desk.app.split(left.id, into: 2)
    guard left.panes.panes.count == 2 else { return context.check("there are two panes", false) }
    let right = left.panes.panes[1], other = right.page.header
    desk.app.openFolder(desk.work, in: right.id)
    left.window?.layoutIfNeeded()
    func isNamed(_ header: PageHeader, _ name: String, _ folder: FileID) -> Bool {
        !header.isHidden && !header.folder.isHidden && header.folder.title == name && header.folder.toolTip == folder.path
            && header.folder.accessibilityLabel() == "Folder \(name)"
    }
    context.check("each pane names its folder", isNamed(header, "docs", desk.docs) && isNamed(other, "work", desk.work)
        && header.folder.frame.maxX < header.contents.frame.minX, "\(header.folder.title) \(other.folder.title)")
    context.check("also without a file, and nothing else then", right.fileInPage == nil && other.contents.isHidden
        && other.preview.isHidden && other.lock.isHidden && other.words.isHidden && right.page.message.frame.minY >= PageView.headerHeight,
        "\(right.page.message.frame)")

    // As narrow as a pane can be.
    let size = header.frame.size, margin = header.margin
    header.setFrameSize(NSSize(width: LayoutMode.smallestPane, height: PageView.headerHeight))
    header.margin = 16
    header.layoutSubtreeIfNeeded()
    context.check("the switch fits beside it", !header.folder.isHidden && header.folder.frame.maxX < header.contents.frame.minX
        && header.preview.frame.maxX <= header.bounds.width - header.margin, "\(header.folder.frame) \(header.preview.frame)")
    header.setLock(true, reason: "test")
    header.layoutSubtreeIfNeeded()
    context.check("and nothing overlaps when locked", header.preview.frame.maxX <= header.lock.frame.minX,
                  "\(header.folder.isHidden) \(header.preview.frame) \(header.lock.frame)")
    header.setFrameSize(size)
    header.margin = margin
    left.panes.focus(left)

    var offered: NSMenu?
    other.popUp = { menu, _ in offered = menu }
    other.folder.performClick(nil)
    let titles = offered?.items.map(\.title) ?? []
    context.check("a click makes that pane the one in use and offers folders", left.panes.focused === right
        && titles.contains("docs") && titles.contains("work") && titles.last == "Choose Folder…"
        && offered?.items.last?.action == #selector(WindowController.openFolder(_:)), "\(titles)")
    if let item = offered?.items.first(where: { $0.title == "docs" }), let action = item.action {
        _ = (item.target as? NSObject)?.perform(action, with: item)
    }
    // The folder is looked at off the main thread before it opens.
    _ = await desk.until { right.currentFolder == desk.docs }
    context.check("the choice opens in that pane", right.currentFolder == desk.docs && other.folder.title == "docs"
        && desk.app.windows.count == 2, "\(other.folder.title) \(desk.app.windows.count)")

    await desk.app.join(right.id)
    left.window?.layoutIfNeeded()
    context.check("without the split the name goes", left.panes.panes.count == 1 && header.folderName == nil
        && header.folder.isHidden && header.contents.frame == alone, "\(header.contents.frame)")
    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
}

/// Folders the owner keeps: the star, the File menu, names of their own, and finding one again.
@MainActor func checkSavedFolders(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    desk.app.split(left.id, into: 2)
    guard left.panes.panes.count == 2 else { return context.check("there are two panes", false) }
    let right = left.panes.panes[1], button = left.sidebar.saveButton
    desk.app.openFolder(desk.work, in: right.id)
    left.panes.focus(right)
    func isFilled(_ filled: Bool) -> Bool {
        button.contentTintColor == (filled ? .controlAccentColor : .secondaryLabelColor)
            && button.accessibilityLabel() == (filled ? "Remove from Saved Folders" : "Save Folder")
    }
    func press(_ item: NSMenuItem?) {
        guard let item, let action = item.action else { return }
        _ = (item.target as? NSObject)?.perform(action, with: item)
    }

    let wasEmpty = isFilled(false)
    button.performClick(nil)
    let isSaved = desk.app.session.favorites == [desk.work] && isFilled(true)
    left.panes.focus(left)
    let isOthers = isFilled(false)
    left.panes.focus(right)
    button.performClick(nil)
    context.check("the star saves the folder in use",
                  wasEmpty && isSaved && isOthers && desk.app.session.favorites.isEmpty && isFilled(false),
                  "\(wasEmpty) \(isSaved) \(isOthers) \(desk.app.session.favorites)")

    let names = { desk.app.session.folderNames }
    let saved = SavedFolders({ desk.app.session.favorites }, names: names)
    let recents = RecentFolders({ desk.app.session.recents }, names: names)
    let file = Menus.main(recents: recents, saved: saved).items.compactMap(\.submenu).first { $0.title == "File" }
    let save = file?.items.first { $0.action == #selector(WindowController.saveFolder(_:)) } ?? NSMenuItem()
    let list = file?.items.first { $0.title == "Saved Folders" }?.submenu ?? NSMenu()
    saved.menuNeedsUpdate(list)
    let isNone = list.items.map(\.title) == ["No Saved Folders"] && list.items.first?.isEnabled == false
    _ = right.validateMenuItem(save)
    let before = save.title
    right.saveFolder(nil)
    _ = right.validateMenuItem(save)
    context.check("File ▸ Save Folder does the same", before == "Save Folder" && save.title == "Remove from Saved Folders"
        && desk.app.session.favorites == [desk.work] && isFilled(true), "\(before) \(save.title)")

    // Named as the owner would: a right click on its row, then Rename….
    func rename(to typed: String?) async -> Bool {
        _ = desk.takeSent()
        desk.names = typed.map { [$0] } ?? []
        press(left.sidebar.folderMenu.commands(for: desk.work).first { $0.title == "Rename…" })
        var asked = false
        return await desk.until {
            asked = asked || desk.takeSent().contains { $0.hasPrefix("name folder") }
            return asked
        }
    }
    let wasAsked = await rename(to: " Thesis ")
    _ = await desk.until { names()[desk.work] == "Thesis" }
    let wasAskedAgain = await rename(to: nil)
    context.check("a saved folder takes a name, and Cancel keeps it", wasAsked && wasAskedAgain && names()[desk.work] == "Thesis"
        && left.sidebar.folderButton.title == "Thesis" && right.page.header.folder.title == "Thesis",
        "\(names()) \(left.sidebar.folderButton.title) \(right.page.header.folder.title)")

    saved.menuNeedsUpdate(list)
    context.check("File ▸ Saved Folders lists them by name", isNone && list.items.map(\.title) == ["Thesis"]
        && list.items.first?.action == #selector(WindowController.openRecent(_:)), "\(list.items.map(\.title))")

    left.panes.focus(left)
    if let item = list.items.first { left.openRecent(item) }
    _ = await desk.until { left.currentFolder == desk.work }
    context.check("a saved folder opens in the pane in use",
                  left.currentFolder == desk.work && right.currentFolder == desk.work, left.currentFolder?.path ?? "")

    _ = await rename(to: "")
    let isGiven = await desk.until { names()[desk.work] == nil }
    context.check("an empty name takes the name away", isGiven && left.sidebar.folderButton.title == "work",
                  left.sidebar.folderButton.title)

    let wasAskedOwn = await rename(to: "work")
    context.check("Rename with the folder's own name stores nothing", wasAskedOwn && names()[desk.work] == nil, "\(names())")

    _ = await rename(to: "Thesis")
    _ = await desk.until { names()[desk.work] == "Thesis" }
    let title = left.window?.title
    _ = await rename(to: " work ")
    let isPlain = await desk.until { names()[desk.work] == nil }
    context.check("a given name titles the window, and the own name typed over it is not stored",
                  title == "Thesis" && isPlain && left.window?.title == "work",
                  "\(title ?? "") \(names()) \(left.window?.title ?? "")")

    // A saved folder that was never there, as one that was moved is not.
    let lost = desk.file("lost"), found = desk.file("found")
    try FileManager.default.createDirectory(at: found.url, withIntermediateDirectories: true)
    desk.app.openFolder(desk.docs, in: left.id)
    _ = await desk.until { left.currentFolder == desk.docs }
    desk.app.change {
        $0.setFavorite(lost.url, true)
        $0.setFolderName(lost, "Old")
        // Used lately, too.
        $0.switchFolder(left.id, to: lost.url)
        $0.switchFolder(left.id, to: desk.docs.url)
    }
    let wasRecent = desk.app.session.recents.contains(lost)
    let menu = left.sidebar.folderMenu
    func lookFor() async -> Bool {
        left.container.toggleFolderMenu()
        let isFound = await desk.until { menu.missing.contains(lost) }
        guard isFound else { return false }
        menu.field.stringValue = "Old"
        menu.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        return menu.shownFolders == [lost] && menu.highlighted == lost
    }
    /// Return does what a click on the row does.
    func choose() {
        _ = menu.control(menu.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline))
    }
    let isListed = await lookFor()
    let offered = menu.commands(for: lost).map(\.title)
    desk.picked = nil
    choose()
    let isUnchanged = desk.app.session.favorites == [desk.work, lost] && names()[lost] == "Old"
    let isListedAgain = await lookFor()
    desk.picked = found.url
    choose()
    _ = await desk.until { left.currentFolder == found }
    context.check("a lost folder can be found again", isListed && isListedAgain && isUnchanged && wasRecent
        && offered == ["Rename…", "Remove from Saved Folders", "Locate…"]
        && desk.app.session.favorites == [desk.work, found] && names() == [found: "Old"]
        && !desk.app.session.recents.contains(lost) && left.currentFolder == found
        && left.sidebar.folderButton.title == "Old",
        "\(isListed) \(isListedAgain) \(isUnchanged) \(wasRecent) \(offered) \(desk.app.session.favorites) \(names())")

    let start = StartWindowController(app: desk.app)
    let shown = (start.saved + start.recents).map { $0.identifier?.rawValue ?? "" }
    context.check("the start window lists saved folders first, none twice",
                  start.saved.map(\.title) == ["work", "Old"] && !start.recents.isEmpty && Set(shown).count == shown.count,
                  "\(start.saved.map(\.title)) \(start.recents.map(\.title))")

    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
}

/// What changes around a pane while another one is in use: the disk, the settings, its tabs, and what is dropped on it.
@MainActor func checkPanesInChange(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    let plan = desk.file("work/plan.md")
    try desk.write("x", to: "work/disk.dmg")
    try desk.write("x", to: "work/.secret.md")
    try desk.write("Nothing to list here.\n", to: "work/plain.txt")
    desk.app.split(left.id, into: 2)
    guard left.panes.panes.count == 2 else { return context.check("there are two panes", false) }
    let right = left.panes.panes[1]
    desk.app.openFolder(desk.work, in: right.id)
    await desk.open("work/plan.md", in: right)
    left.panes.focus(left)
    await desk.open("docs/README.md", in: left)

    func names(_ tree: FolderTreeView) -> [String] {
        (0..<tree.outline.numberOfRows).compactMap { (tree.outline.item(atRow: $0) as? TreeRow)?.name }.sorted()
    }
    let few = ["plain.txt", "plan.md"], all = [".secret.md", "disk.dmg", "plain.txt", "plan.md"]
    left.panes.focus(right)
    let isShort = await desk.until { names(right.tree) == few }
    left.panes.focus(left)
    left.toggleAllFiles(nil)
    left.toggleHiddenFiles(nil)
    left.panes.focus(right)
    let isLong = await desk.until { names(right.tree) == all }
    let long = names(right.tree)
    left.panes.focus(left)
    left.toggleAllFiles(nil)
    left.toggleHiddenFiles(nil)
    left.panes.focus(right)
    let isShortAgain = await desk.until { names(right.tree) == few }
    context.check("what is listed follows in a pane that was not in use", isShort && isLong && isShortAgain,
                  "\(isShort) \(long) \(names(right.tree))")

    func headings() -> [String] { left.sidebar.outline.headings.map(\.text) }
    let hasRight = await desk.until { headings() == ["Plan"] }
    left.panes.focus(left)
    let hasLeft = await desk.until { headings() == ["Local environment"] }
    // Another tab comes to the front in the pane that is not in use, and one without headings. Not by opening it, which
    // also takes the keyboard there.
    desk.app.changeTabs(right.id) { $0.open(desk.file("work/plain.txt"), permanent: true) }
    _ = await desk.until { right.fileInPage == desk.file("work/plain.txt") }
    let isLefts = headings() == ["Local environment"] && left.panes.focused === left
    left.panes.focus(right)
    let isEmpty = headings().isEmpty
    desk.app.open(plan, permanent: true, in: right.id)
    _ = await desk.until { right.fileInPage == plan }
    let hasRightAgain = await desk.until { headings() == ["Plan"] }
    context.check("the outline is that of the pane in use", hasRight && hasLeft && isLefts && isEmpty && hasRightAgain,
                  "\(hasRight) \(hasLeft) \(isLefts) \(isEmpty) \(hasRightAgain) \(headings())")

    // The folder goes elsewhere on the disk, under text that is not saved.
    await desk.type("typed ", in: right)
    let moved = desk.file("moved")
    try FileManager.default.moveItem(at: desk.work.url, to: moved.url)
    desk.app.lookAtDisk()
    let isNoticed = await desk.until { desk.documents.status(plan) != .changed && right.tree.outline.numberOfRows == 0 }
    let kept = await desk.text("work/plan.md", in: right)
    context.check("a folder that was moved keeps its pane, its tabs and its text", isNoticed && kept.contains("typed ")
        && right.currentFolder == desk.work && right.activeFile == plan && left.currentFolder == desk.docs
        && !desk.documents.unsaved(in: [plan]).isEmpty && desk.takeQuestions().isEmpty,
        "\(isNoticed) \(desk.documents.status(plan)) \(names(right.tree)) \(kept)")

    desk.app.openFolder(moved.url, in: right.id)
    let isListed = await desk.until { right.currentFolder == moved && names(right.tree) == few }
    right.showPreviousFolder(nil)
    _ = await desk.until { right.fileInPage == plan }
    let back = await desk.text("work/plan.md", in: right)
    context.check("its new place opens, and the text is one step back", isListed && right.currentFolder == desk.work
        && back.contains("typed "), "\(isListed) \(right.currentFolder?.path ?? "") \(back)")

    try FileManager.default.moveItem(at: moved.url, to: desk.work.url)
    desk.app.lookAtDisk()
    let isBack = await desk.until { desk.documents.status(plan) == .changed && names(right.tree) == few }
    let isSaved = await desk.app.save([plan])
    context.check("back in its place it is listed and can be saved", isBack && isSaved
        && desk.onDisk("work/plan.md").contains("typed "), "\(isBack) \(isSaved) \(desk.onDisk("work/plan.md"))")

    let pasteboard = NSPasteboard.withUniqueName(), item = NSPasteboardItem()
    defer { pasteboard.releaseGlobally() }
    item.setString(desk.file("docs/guides").url.absoluteString, forType: .fileURL)
    pasteboard.writeObjects([item])
    left.panes.focus(left)
    let isTaken = right.content.performDragOperation(TestDrag(pasteboard))
    _ = await desk.until { right.currentFolder == desk.file("docs/guides") }
    context.check("a folder dropped on a pane opens there", isTaken && right.currentFolder == desk.file("docs/guides")
        && left.currentFolder == desk.docs && left.panes.focused === right && left.sidebar.tree === right.tree
        && desk.app.windows.count == 2, "\(right.currentFolder?.path ?? "") \(left.currentFolder?.path ?? "")")
    desk.app.openFolder(desk.work, in: right.id)
    left.panes.focus(left)
    let isTakenByPage = right.web.performDragOperation(TestDrag(pasteboard))
    _ = await desk.until { right.currentFolder == desk.file("docs/guides") }
    context.check("also on its page", isTakenByPage && right.currentFolder == desk.file("docs/guides")
        && left.currentFolder == desk.docs && left.panes.focused === right)

    // The page reports the cursor after each key, and the header is told each time.
    desk.app.openFolder(desk.work, in: right.id)
    left.window?.layoutIfNeeded()
    let start = ContinuousClock.now
    for _ in 0..<200 {
        right.showHeader()
        right.page.header.layoutSubtreeIfNeeded()
    }
    let each = (ContinuousClock.now - start) / 200
    context.check("the header takes less than a millisecond", each < .milliseconds(1), "\(each)")

    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
}

/// Close Pane in the first one, which is empty. What the others show must stay in sight, with its text.
@MainActor func checkFirstPaneCloses(_ context: SelfTestContext, _ desk: TestDesk, of count: Int) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    desk.app.split(left.id, into: count)
    let others = Array(left.panes.panes.dropFirst())
    guard others.count == count - 1 else { return context.check("there are \(count) panes", false) }
    let places = [(desk.work, "work/plan.md"), (desk.file("docs/guides"), "docs/guides/setup.md")].prefix(count - 1)
    for (pane, place) in zip(others, places) {
        desk.app.openFolder(place.0, in: pane.id)
        left.panes.focus(pane)
        await desk.open(place.1, in: pane)
        await desk.type("typed ", in: pane)
    }
    left.panes.focus(left)
    left.closeTab(nil)
    _ = await desk.until { left.panes.panes.count == count - 1 }
    let files = places.map { desk.file($0.1) }
    _ = await desk.until(2) { left.panes.panes.map(\.fileInPage) == files }
    var texts: [String] = []
    for (pane, place) in zip(left.panes.panes, places) { texts.append(await desk.text(place.1, in: pane)) }
    context.check("closing the empty first of \(count) panes leaves the others in sight",
                  left.panes.panes.map(\.currentFolder) == places.map(\.0) && left.panes.panes.map(\.activeFile) == files
                  && texts.allSatisfy { $0.contains("typed ") } && desk.takeQuestions().isEmpty,
                  "\(left.panes.panes.map { "\($0.currentFolder?.url.lastPathComponent ?? "") \(desk.tabs($0))" })")
    context.check("no text is lost by it (\(count) panes)", desk.documents.unsaved() == files.sorted { $0.path < $1.path }
        && Set(files).isSubset(of: desk.app.session.windows.reduce(into: []) { $0.formUnion(desk.app.session.openFiles(in: $1.id)) }))
    desk.answers = [.discard]
    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
}

/// The pane in use stays in use when another closes, and one that closes hands over to the pane that got its tabs.
@MainActor func checkPaneInUseAfterClose(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let left = desk.window(frame: NSRect(x: 60, y: 60, width: 1200, height: 700))
    left.container.reducesMotion = { true }
    desk.app.split(left.id, into: 3)
    guard left.panes.panes.count == 3 else { return context.check("there are three panes", false) }
    let second = left.panes.panes[1], third = left.panes.panes[2]
    left.panes.focus(third)
    await desk.app.join(second.id)
    let isKept = left.panes.panes.count == 2 && left.panes.focused === third

    desk.app.split(left.id, into: 3)
    guard left.panes.panes.count == 3 else { return context.check("there are three panes again", false) }
    let last = left.panes.panes[2]
    left.panes.focus(last)
    await desk.app.join(last.id)
    context.check("after a pane closes, the one that got its tabs is in use, or still the one that was",
                  isKept && left.panes.panes.count == 2 && left.panes.focused === third && left.sidebar.tree === third.tree,
                  "\(isKept) \(left.panes.panes.firstIndex { $0 === left.panes.focused } ?? -1)")
    for id in Array(desk.app.windows.keys) { await desk.app.closeWindow(id) }
    desk.app.closeStart()
}
