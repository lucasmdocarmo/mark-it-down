import AppKit
import MarkITDownCore

private func file(_ path: String) -> FileID { FileID(URL(filePath: "/nowhere/" + path)) }

private let readme = file("docs/README.md"), notes = file("docs/notes.txt"), other = file("docs/other.md")
private let setup = file("docs/guides/setup.md"), docker = file("docs/guides/docker.md"), ports = file("docs/guides/ports.md")

extension SelfTestSuite {
    /// The tab bar and its piles, through the views' own mouse, key and drag handlers.
    static let tabs = SelfTestSuite(name: "tabs") { context in
        let desk = TabDesk()
        defer { desk.close() }
        try await checkPiles(context, desk)
        try await checkHovering(context, desk)
        try await checkHoverEnds(context, desk)
        try await checkKeys(context, desk)
        checkDrags(context, desk)
        checkClicksAndMenus(context, desk)
        checkFit(context, desk)
        checkAccessibility(context, desk)
        try savePictures(context, desk)
    }
}

/// README, a pile of three with setup in front, notes.
@MainActor private func threeTabs(_ desk: TabDesk, width: CGFloat = 1100) -> TabHost {
    let host = TabHost(on: desk, width: width)
    host.set { strip in
        for file in [readme, setup, notes] { strip.open(file, permanent: true) }
        for file in [docker, ports, setup] { strip.pile(file: file, onto: strip.items[1].id) }
        strip.select(file: setup)
        strip.select(file: notes)
    }
    return host
}

/// Waits for a state rather than a time. The watchdog of the run is far behind.
@MainActor private func wait(until isTrue: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(5)
    while !isTrue() {
        if ContinuousClock.now > deadline { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

// MARK: Every row of the table in 4.4

@MainActor private func checkPiles(_ context: SelfTestContext, _ desk: TabDesk) async throws {
    var host = TabHost(on: desk)
    host.set { for file in [readme, setup, notes] { $0.open(file, permanent: true) } }
    let before = host.bar.picture.tiffRepresentation
    var drag = host.drag(from: host.point(notes))
    context.check("over the middle of a tab, a drag is taken", host.over(drag, host.point(readme)) == .move)
    context.check("and shows onto before the drop", host.bar.dropTarget == .onto(host.item(readme).id) && host.actions.isEmpty)
    let onto = host.bar.picture.tiffRepresentation
    host.over(drag, host.point(readme, 0.1))
    context.check("near the left edge it shows between", host.bar.dropTarget == .between(before: host.item(readme).id))
    let between = host.bar.picture.tiffRepresentation
    context.check("the two look different, and unlike no drag", Set([before, onto, between]).count == 3)
    context.check("with a line that stands on the page's edge", host.bar.dropMark.convert(host.bar.dropMark.bounds, to: host.bar).maxY == 40)
    host.over(drag, host.point(readme, 0.9))
    context.check("near the right edge it shows the next gap", host.bar.dropTarget == .between(before: host.item(setup).id))
    host.bar.draggingExited(nil)
    context.check("nothing is marked once the drag has left", host.bar.dropTarget == nil && host.bar.picture.tiffRepresentation == before)

    host.drop(drag, host.point(readme))
    context.check("a tab dropped on a tab makes a pile", host.layout == [[readme, notes], [setup]], "\(host.actions)")
    drag = host.drag(from: host.point(setup))
    host.drop(drag, host.point(readme, 0.1))
    context.check("dropped near an edge, it reorders", host.layout == [[setup], [readme, notes]], "\(host.actions)")
    host.drop(host.drag(from: host.point(setup)), host.point(notes))
    context.check("a tab dropped on a pile joins it", host.layout == [[readme, notes, setup]])

    host = threeTabs(desk)
    host.set { $0.open(other, permanent: true); $0.pile(file: readme, onto: $0.items.last!.id) }
    host.drop(host.drag(from: host.point(readme)), host.point(setup))
    context.check("a pile dropped on a pile makes one pile", host.layout.contains([setup, docker, ports, other, readme])
        || host.layout.contains([docker, ports, setup, other, readme]), "\(host.layout)")

    host = threeTabs(desk)
    let tree = NSPasteboard.withUniqueName()
    defer { tree.releaseGlobally() }
    tree.writeObjects([TabPayload.file(window: nil, other).pasteboardItem])
    host.drop(tree, host.point(readme))
    context.check("a file from the tree goes out as received, with its target",
                  host.actions == [.receive(.file(window: nil, other), at: .onto(host.item(readme).id))], "\(host.actions)")
    context.check("and piles with the tab", host.layout[0] == [readme, other])

    host = threeTabs(desk)
    host.click(host.point(setup))
    context.check("a click on the pile selects its front file", host.strip.activeFile == setup, "\(host.actions)")

    host = threeTabs(desk)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.clickRow(host.listed.firstIndex(of: "docker.md")!)
    context.check("a click in the list makes that file the active tab and the front",
                  host.strip.activeFile == docker && host.item(setup).front == docker && host.list == nil, "\(host.actions)")

    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.drop(host.dragRow(host.listed.firstIndex(of: "ports.md")!), host.point(readme, 0.1))
    context.check("a file dragged out of the list leaves the pile",
                  host.layout.first == [ports] && !host.item(setup).files.contains(ports), "\(host.layout)")
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.drop(host.dragRow(0), host.point(ports, 0.1))
    context.check("a pile of one becomes a normal tab", host.strip.items.allSatisfy { !$0.isPile }, "\(host.layout)")

    host = threeTabs(desk)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.clickRow(1, fromRight: 14)
    context.check("the ✕ in the list closes that file and leaves the list open",
                  host.item(setup).files.count == 2 && host.listed.count == 3, "\(host.actions) \(host.listed)")
    host.clickRow(0, fromRight: 14)
    context.check("the list goes when the pile does", host.list == nil && !host.strip.items.contains(where: \.isPile))

    host = threeTabs(desk)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.clickRow(1, meanwhile: { host.set([docker]) })
    context.check("an update between press and release loses no click", host.list == nil && host.actions.count == 1, "\(host.actions)")

    host = threeTabs(desk)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.clickRow(2, fromRight: 14)
    host.clickListAtPointer()
    context.check("a second click on the last ✕ doesn't unpile", host.actions.count == 1 && host.item(setup).files.count == 2, "\(host.actions)")
    host.pointer.x -= 20
    host.clickListAtPointer()
    context.check("but a click after moving does", host.strip.items.allSatisfy { !$0.isPile })

    host = threeTabs(desk)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    host.clickRow(3)
    context.check("Unpile All in the list makes tabs of the files", host.strip.items.count == 5 && host.list == nil)
}

// MARK: Hovering

@MainActor private func checkHovering(_ context: SelfTestContext, _ desk: TabDesk) async throws {
    let host = threeTabs(desk)
    let start = ContinuousClock.now
    host.enter(setup)
    context.check("the list doesn't open at once", host.list == nil)
    let opened = try await wait { host.list != nil }
    context.check("the list opens, and not before 200 ms", opened && ContinuousClock.now - start >= .milliseconds(200))
    context.check("the list holds all files of the pile", host.listed == ["setup.md", "docker.md", "ports.md", "Unpile All"]
        || host.listed == ["docker.md", "ports.md", "setup.md", "Unpile All"], "\(host.listed)")
    context.check("the list never takes the keyboard", host.list?.canBecomeKey == false && NSApp.keyWindow == nil && !NSApp.isActive)
    if let list = host.list {
        let tab = host.window.convertToScreen(host.bar.convert(host.tab(setup), to: nil))
        context.check("no gap between the tab and its list", list.frame.maxY >= tab.minY && list.frame.minX <= tab.midX
            && list.frame.maxX >= tab.midX, "\(list.frame) \(tab)")
    }

    // The second host left its tab later. Once its list has closed, the first one's would have, too.
    let control = threeTabs(desk)
    control.bar.openList(of: control.item(setup), byKeyboard: false)
    host.leave(setup)
    host.enterList()
    let left = ContinuousClock.now
    control.leave(setup)
    let closed = try await wait { control.list == nil }
    context.check("the list closes once the pointer is gone, and not before 280 ms",
                  closed && ContinuousClock.now - left >= .milliseconds(280))
    context.check("the list survives the way from the tab to it", host.list != nil)
    host.leaveList()
    host.enter(setup)
    control.enter(setup)
    _ = try await wait { control.list != nil }
    control.leave(setup)
    _ = try await wait { control.list == nil }
    context.check("and the way back", host.list != nil)

    let other = threeTabs(desk)
    other.enter(setup)
    _ = try await wait { other.list != nil }
    other.goToList(from: setup)
    control.enter(setup)
    _ = try await wait { control.list != nil }
    control.leave(setup)
    _ = try await wait { control.list == nil }
    context.check("it stays when it is entered before the tab is left", other.list != nil)
    other.clickRow(other.listed.count - 1)
    context.check("so that Unpile All can be clicked", !other.strip.items.contains(where: \.isPile) && other.list == nil)

    context.check("Escape closes it", host.bar.handleKey(host.key(Key.escape)) && host.list == nil)
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    context.check("a hovered list leaves the arrows and Return to the text",
                  !host.bar.handleKey(host.key(Key.down)) && !host.bar.handleKey(host.key(Key.enter)) && host.list != nil)
    host.bar.closeList()

    host.enter(setup)
    host.leave(setup)
    control.enter(setup)
    _ = try await wait { control.list != nil }
    context.check("passing over a pile opens nothing", host.list == nil)
    control.bar.closeList()

    _ = host.drag(from: host.point(readme))
    host.enter(setup)
    control.enter(setup)
    _ = try await wait { control.list != nil }
    context.check("no list opens during a drag from this bar", host.list == nil)
    let drag = host.started.last
    control.over(drag, control.point(setup))
    context.check("a drag that comes in closes an open list", control.list == nil)
    control.enter(setup)
    host.bar.dragFinished(at: host.window.frame.origin, operation: [], cancelled: true)
    host.enter(setup)
    _ = try await wait { host.list != nil }
    context.check("nor during a drag from elsewhere, and afterwards they open again", host.list != nil && control.list == nil)
}

/// What ends or prevents a list that was opened by hovering, other than the pointer moving away.
@MainActor private func checkHoverEnds(_ context: SelfTestContext, _ desk: TabDesk) async throws {
    let host = threeTabs(desk), control = threeTabs(desk)
    host.enter(setup)
    _ = try await wait { host.list != nil }
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    context.check("the list closes when the app loses focus", host.list == nil)

    host.bar.openList(of: host.item(setup), byKeyboard: false)
    control.bar.openList(of: control.item(setup), byKeyboard: false)
    NSApp.postEvent(control.key(Key.escape), atStart: false)
    context.check("Escape closes the lists over all windows of the app", try await wait { host.list == nil && control.list == nil })

    host.window.openSheet = NSWindow()
    host.enter(setup)
    control.enter(setup)
    _ = try await wait { control.list != nil }
    context.check("no list opens over a sheet", host.list == nil)
    host.window.openSheet = nil

    host.enter(setup)
    _ = try await wait { host.list != nil }
    let pile = host.item(setup).id
    host.set { $0.move(item: pile, before: nil) }
    context.check("the list closes when its tab moves away from a resting pointer", try await wait { host.list == nil })

    // The pointer rests on the ✕ of the first tab, which goes. The next one takes its place.
    host.enter(readme)
    host.set { $0.close(file: readme) }
    let next = host.view(at: host.point(notes)) as? TabView
    context.check("the tab that slides under the pointer looks hovered", next?.isHovered == true)
}

// MARK: Keys

@MainActor private func checkKeys(_ context: SelfTestContext, _ desk: TabDesk) async throws {
    let host = threeTabs(desk)
    let open = host.key(Key.down, [.option, .command])
    context.check("⌥⌘↓ is not taken when the active tab is no pile", !host.bar.performKeyEquivalent(with: open) && host.list == nil)
    host.set { $0.select(file: setup) }
    context.check("⌥⌘↓ opens the list of the active pile", host.window.performKeyEquivalent(with: open) && host.list != nil)
    let front = host.list?.selected
    context.check("starting at the front file", front == host.item(setup).files.firstIndex(of: setup), "\(front ?? -1)")

    // Through the app's queue, which is the way real keys come.
    NSApp.postEvent(host.key(Key.down), atStart: false)
    context.check("↓ goes to the list", try await wait { host.list?.selected == (front! + 1) % 4 })
    NSApp.postEvent(host.key(Key.up), atStart: false)
    context.check("↑ goes back", try await wait { host.list?.selected == front })
    host.bar.openList(of: host.item(setup), byKeyboard: true)
    while host.listed[host.list!.selected!] != "docker.md" { _ = host.bar.handleKey(host.key(Key.down)) }
    NSApp.postEvent(host.key(Key.enter), atStart: false)
    context.check("Return picks", try await wait { host.strip.activeFile == docker } && host.list == nil, "\(host.actions)")

    host.bar.openPileList()
    NSApp.postEvent(host.key(Key.escape), atStart: false)
    context.check("Escape closes without picking", try await wait { host.list == nil } && host.strip.activeFile == docker)
    host.bar.openPileList()
    context.check("another key closes the list and is not swallowed", !host.bar.handleKey(host.key(0)) && host.list == nil)
}

// MARK: Drags between windows and out of them

@MainActor private func checkDrags(_ context: SelfTestContext, _ desk: TabDesk) {
    let one = threeTabs(desk), two = TabHost(on: desk)
    two.set { $0.open(other, permanent: true) }
    let pile = one.item(setup)
    two.drop(one.drag(from: one.point(setup)), two.point(other, 0.9), from: one)
    context.check("a pile dropped in another window goes out there, naming the window it left",
                  two.actions == [.receive(.item(window: one.id, pile.id), at: .between(before: nil))], "\(two.actions)")
    context.check("and moves", two.layout.count == 2 && Set(two.layout[1]) == Set(pile.files) && one.layout == [[readme], [notes]]
        && two.strip.activeFile == setup, "\(two.layout) \(one.layout)")
    context.check("which is no drop on the desktop", one.actions.isEmpty, "\(one.actions)")

    two.bar.openList(of: two.item(setup), byKeyboard: false)
    one.drop(two.dragRow(two.listed.firstIndex(of: "ports.md")!), one.point(notes), from: two)
    context.check("a file from a list piles onto a tab of another window",
                  one.actions == [.receive(.file(window: two.id, ports), at: .onto(one.item(notes).id))]
                    && one.item(notes).files == [notes, ports] && !two.layout.joined().contains(ports), "\(one.actions)")

    let empty = TabHost(on: desk)
    empty.drop(one.drag(from: one.point(readme)), NSPoint(x: 300, y: 20), from: one)
    context.check("a bar without tabs takes a drop", empty.layout == [[readme]])

    let host = threeTabs(desk)
    let outside = NSPoint(x: -5000, y: -5000), id = host.item(setup).id
    _ = host.drag(from: host.point(setup))
    host.bar.dragFinished(at: outside, operation: [], cancelled: false)
    context.check("a tab dropped outside every window goes out with the place",
                  host.actions == [.dropOnDesktop(.item(window: host.id, id), at: outside)], "\(host.actions)")
    host.bar.openList(of: host.item(setup), byKeyboard: false)
    let first = host.item(setup).files[0]
    _ = host.dragRow(0)
    host.bar.dragFinished(at: outside, operation: [], cancelled: false)
    context.check("so does a file from the list", host.actions.last == .dropOnDesktop(.file(window: host.id, first), at: outside))
    let count = host.actions.count
    _ = host.drag(from: host.point(setup))
    host.bar.dragFinished(at: outside, operation: [], cancelled: true)
    _ = host.drag(from: host.point(setup))
    let page = NSPoint(x: host.window.frame.midX, y: host.window.frame.midY)
    host.bar.dragFinished(at: page, operation: [], cancelled: false)
    context.check("Escape, and a drop on the page, do nothing", host.actions.count == count)

    context.check("a tab dropped on itself does nothing",
                  !host.drop(host.drag(from: host.point(setup)), host.point(setup)) && host.actions.count == count)
    context.check("the ✕ is no handle to drag by", host.drag(from: NSPoint(x: host.tab(notes).maxX - 14, y: 25)) == nil)
    let stale = host.drag(from: host.point(notes))
    host.set { $0.close(file: notes) }
    context.check("a tab closed during its drag is refused", !host.drop(stale, host.point(readme)) && host.actions.count == count)

    let foreign = NSPasteboard.withUniqueName()
    defer { foreign.releaseGlobally() }
    var refused = true
    for rubbish in [Data(), Data("{}".utf8), Data([0xFF, 0x00]), Data("{\"item\":{\"window\":1}}".utf8),
                    Data("{\"file\":{\"_1\":{\"path\":\"../x\"}}}".utf8)] {
        foreign.clearContents()
        foreign.setData(rubbish, forType: TabPayload.type)
        refused = refused && host.over(foreign, host.point(readme)) == [] && host.bar.dropTarget == nil
            && !host.drop(foreign, host.point(readme))
    }
    context.check("our type with rubbish in it is ignored", refused && host.actions.count == count)

    let crowded = TabHost(on: desk, width: 640)
    crowded.set { strip in (1...15).forEach { strip.open(file("docs/chapter-\($0).md"), permanent: true) } }
    let tabs = crowded.strip.items.map(\.id), area = crowded.bar.tabArea
    let seen = tabs.filter { crowded.bar.frame(ofItem: $0)!.intersects(area) }
    crowded.over(crowded.drag(from: crowded.point(file("docs/chapter-14.md"))), NSPoint(x: 40, y: 25))
    context.check("left of the tabs, a drop goes before the first one in sight", seen.count < 15
        && crowded.bar.dropTarget == .between(before: seen.first), "\(String(describing: crowded.bar.dropTarget))")
    crowded.set { $0.select(tabs[0]) }
    crowded.over(crowded.started.last, NSPoint(x: 620, y: 25))
    let last = tabs.lastIndex { crowded.bar.frame(ofItem: $0)!.intersects(area) }!
    context.check("right of them, after the last one in sight", crowded.bar.dropTarget == .between(before: tabs[last + 1]),
                  "\(String(describing: crowded.bar.dropTarget))")

    let pinned = threeTabs(desk)
    pinned.set { $0.setPinned($0.items[0].id, true) }
    pinned.over(pinned.drag(from: pinned.point(notes)), pinned.point(readme, 0.1))
    context.check("the mark keeps to the place the strip will give, after the pinned tabs",
                  pinned.bar.dropTarget == .between(before: pinned.item(setup).id))
}

// MARK: Clicks and menus

@MainActor private func checkClicksAndMenus(_ context: SelfTestContext, _ desk: TabDesk) {
    var host = threeTabs(desk)
    host.click(host.point(readme))
    context.check("a click selects", host.actions == [.select(host.item(readme).id)] && host.strip.activeFile == readme)
    host.click(NSPoint(x: host.tab(notes).maxX - 14, y: 25))
    context.check("the ✕ closes", host.actions.last == .close(notes) && host.layout.count == 2)
    let window = host.window
    host.view(at: host.point(readme))?.otherMouseUp(with: MiddleClick(host.bar.convert(host.point(readme), to: nil)))
    context.check("a middle click closes", host.actions.last == .close(readme) && host.layout.count == 1)
    let pile = host.item(setup).id
    host.view(at: host.point(setup))?.otherMouseUp(with: MiddleClick(host.bar.convert(host.point(setup), to: nil)))
    context.check("on a pile it closes the pile", host.actions.last == .closePile(pile) && host.layout.isEmpty)
    host.click(NSPoint(x: 700, y: 25))
    context.check("empty bar space moves the window", window.moves == 1)

    host = TabHost(on: desk)
    host.set { $0.open(readme, permanent: true); $0.open(notes, permanent: false) }
    host.click(NSPoint(x: host.tab(readme).midX, y: 4))
    context.check("so does the space above a tab", host.window.moves == 1 && host.actions.isEmpty)
    host.click(host.point(notes), count: 2)
    context.check("a double click makes a temporary tab permanent",
                  host.actions.last == .makePermanent(notes) && !host.item(notes).isTemporary, "\(host.actions)")

    host = threeTabs(desk)
    let common = ["Close Others", "Close All", "", "Pin", "", "Copy Path", "Show in Finder"]
    let single = host.bar.menu(for: host.item(readme)).items.map(\.title)
    context.check("the menu of a tab", single == common, "\(single)")
    let piled = host.bar.menu(for: host.item(setup)).items.map(\.title)
    context.check("the menu of a pile has four more", piled
        == common + ["", "Name Pile…", "Unpile All", "Close Pile", "Pile Tabs From This Folder"], "\(piled)")

    host.choose("Copy Path", on: setup)
    host.choose("Show in Finder", on: setup)
    context.check("Copy Path and Show in Finder name the front file", host.actions == [.copyPath(setup), .showInFinder(setup)])
    host.choose("Pin", on: notes)
    context.check("Pin", host.item(notes).isPinned && host.layout[0] == [notes])
    context.check("a pinned tab offers Unpin", host.bar.menu(for: host.item(notes)).indexOfItem(withTitle: "Unpin") >= 0)

    var asked: String??
    host.bar.askForName = { asked = .some($0); $1("  Guides \n") }
    host.choose("Name Pile…", on: setup)
    context.check("Name Pile asks and names", asked == .some(nil) && host.item(setup).pileName == "Guides")
    host.bar.askForName = { asked = .some($0); $1(" ") }
    host.choose("Name Pile…", on: setup)
    context.check("an empty name takes it away", asked == "Guides" && host.item(setup).pileName == nil)

    host.set { $0.open(file("docs/guides/more.md"), permanent: true) }
    host.choose("Pile Tabs From This Folder", on: setup)
    context.check("Pile Tabs From This Folder", host.item(setup).files.count == 4)
    host.choose("Unpile All", on: setup)
    context.check("Unpile All", host.strip.items.allSatisfy { !$0.isPile } && host.strip.items.count == 6)
    host.choose("Close Others", on: setup)
    context.check("Close Others keeps the pinned tab", host.layout == [[notes], [setup]], "\(host.layout)")
    host.choose("Close All", on: setup)
    context.check("Close All", host.layout == [[notes]])
    host = threeTabs(desk)
    host.choose("Close Pile", on: setup)
    context.check("Close Pile", host.layout == [[readme], [notes]])
}

// MARK: Room

@MainActor private func checkFit(_ context: SelfTestContext, _ desk: TabDesk) {
    let small = TabHost(on: desk, width: 420, height: 320)
    let many = (1...15).map { file("docs/chapter-\($0).md") }
    small.set { strip in
        strip.open(many[0], permanent: true)
        for file in many.dropFirst() { strip.pile(file: file, onto: strip.items[0].id) }
        for file in [readme, notes, other] { strip.open(file, permanent: true) }
        strip.move(item: strip.items[0].id, before: nil)
    }
    small.bar.openList(of: small.item(many[0]), byKeyboard: true)
    let frame = small.list?.frame ?? .infinite
    context.check("in a window of 420 by 320 the list is inside the window", small.window.frame.contains(frame), "\(frame)")

    let host = TabHost(on: desk, width: 420)
    host.set { strip in
        strip.open(many[0], permanent: true)
        for file in many.dropFirst() { strip.pile(file: file, onto: strip.items[0].id) }
    }
    host.bar.openPileList()
    if let list = host.list {
        let row = list.rows[0], scroller = row.enclosingScrollView!
        context.check("15 files show 10 rows", scroller.contentSize.height == 10 * ListRow.height
            && scroller.documentView!.frame.height == 15 * ListRow.height, "\(scroller.contentSize)")
        list.startKeyboard()
        while list.selected != 0 { list.moveSelection(by: 1) }
        context.check("the first row is in view when chosen", scroller.documentVisibleRect.contains(row.frame))
        for _ in 0..<14 { list.moveSelection(by: 1) }
        context.check("and so is the last", scroller.documentVisibleRect.contains(list.rows[14].frame))
    }

    let bar = TabHost(on: desk, width: 640)
    bar.set { $0.open(readme, permanent: true) }
    context.check("no » while the tabs fit", bar.bar.moreButton.isHidden)
    bar.set { strip in many.forEach { strip.open($0, permanent: true) } }
    let room = NSRect(x: 78, y: 0, width: 640 - 78 - 34, height: 40)
    var allVisible = true
    for file in many + [readme] {
        bar.set { $0.select(file: file) }
        allVisible = allVisible && room.contains(bar.tab(file)) && bar.tab(file).width >= 96
    }
    context.check("» appears when they don't", !bar.bar.moreButton.isHidden)
    context.check("the active tab is always fully visible", allVisible)
    bar.set { $0.pile(file: notes, onto: $0.items[3].id) }
    bar.bar.moreButton.performClick(nil)
    context.check("» lists every file, piled ones included", bar.listed.count == 17 && bar.listed.contains("notes.txt"), "\(bar.listed)")
    bar.clickRow(2)
    context.check("and a click there goes to the file", bar.strip.activeFile == bar.strip.items.flatMap(\.files)[2])
    bar.bar.moreButton.performClick(nil)
    bar.window.setContentSize(NSSize(width: 500, height: 640))
    context.check("resizing closes the list and keeps the active tab in view", bar.list == nil
        && bar.tab(bar.strip.activeFile!).maxX <= 500 - 34 && bar.tab(bar.strip.activeFile!).minX >= 78)
}

// MARK: Accessibility

@MainActor private func checkAccessibility(_ context: SelfTestContext, _ desk: TabDesk) {
    let host = threeTabs(desk)
    let twin = file("recipes/README.md")
    host.set([docker, notes]) { $0.open(twin, permanent: true); $0.setPinned($0.items[0].id, true) }
    let tab = host.view(at: host.point(twin))!, pile = host.view(at: host.point(setup))!
    context.check("a tab says its name and position, and tabs of the same name their folder",
                  tab.accessibilityLabel() == "README.md, recipes, tab 4 of 4"
                    && host.view(at: host.point(readme))!.accessibilityLabel() == "README.md, docs, tab 1 of 4, pinned",
                  "\(tab.accessibilityLabel() ?? "") \(host.view(at: host.point(readme))!.accessibilityLabel() ?? "")")
    context.check("and whether it is changed", host.view(at: host.point(notes))!.accessibilityLabel() == "notes.txt, tab 3 of 4, changed")
    context.check("a pile is a pop-up button, and changed when a file in it is", pile.accessibilityRole() == .popUpButton
        && pile.accessibilityLabel() == "setup.md, pile of 3 files, tab 2 of 4, changed", pile.accessibilityLabel() ?? "")
    let foreign = NSTrackingArea(rect: pile.bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: host)
    pile.addTrackingArea(foreign)
    pile.updateTrackingAreas()
    context.check("a tab leaves the tooltip's tracking area alone", pile.trackingAreas.contains(foreign))
    context.check("the tooltip is the whole path", pile.toolTip == "/nowhere/docs/guides/setup.md")
    _ = pile.accessibilityPerformPress()
    let card = host.list?.contentView, row = host.list?.rows[host.item(setup).files.firstIndex(of: docker)!]
    context.check("its list is a menu", card?.accessibilityRole() == .menu && row?.accessibilityRole() == .menuItem)
    context.check("whose items say name, folder and state", row?.accessibilityLabel()?.hasPrefix("docker.md, guides, ") == true
        && row?.accessibilityLabel()?.hasSuffix("of 3, changed") == true, row?.accessibilityLabel() ?? "")
    _ = row?.accessibilityPerformPress()
    context.check("and can be pressed", host.strip.activeFile == docker)

    host.bar.reducesMotion = { false }
    host.bar.openPileList()
    let fades = host.list!.alphaValue < 1
    host.bar.reducesMotion = { true }
    host.bar.openPileList()
    context.check("the list fades in, but not with Reduce Motion", fades && host.list!.alphaValue == 1)
    host.bar.closeList()

    let usual = host.bar.picture.tiffRepresentation
    host.bar.increasesContrast = { true }
    context.check("Increase Contrast draws stronger edges", host.bar.picture.tiffRepresentation != usual)
}

// MARK: Pictures for the eye. They stay when the run was given a folder with --support-dir.

@MainActor private func savePictures(_ context: SelfTestContext, _ desk: TabDesk) throws {
    let long = file("docs/a-really-long-name-for-one-chapter-of-the-handbook.md"), twin = file("recipes/README.md")
    var saved = 0
    for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        func save(_ host: TabHost, _ title: String) throws {
            let data = host.picture(height: 360).representation(using: .png, properties: [:])!
            try data.write(to: context.supportDirectory.appending(path: "tabs-\(title)-\(look).png"))
            saved += 1
        }
        for width in [1100, 640, 420] {
            let host = threeTabs(desk, width: CGFloat(width))
            host.window.appearance = NSAppearance(named: name)
            host.set([docker, notes]) { strip in
                strip.setPinned(strip.items[0].id, true)
                strip.open(long, permanent: true)
                strip.open(twin, permanent: false)
                strip.select(file: setup)
            }
            host.bar.openPileList()
            if width < 1100, let tab = host.view(at: host.point(setup)) as? TabView {
                context.check("at \(width) the active tab shows its whole name", tab.frame.width >= tab.nameWidth,
                              "\(tab.frame.width) of \(tab.nameWidth)")
            }
            try save(host, "\(width)")
        }
        let host = threeTabs(desk, width: 640)
        host.window.appearance = NSAppearance(named: name)
        let drag = host.drag(from: host.point(notes))
        host.over(drag, host.point(setup))
        try save(host, "onto")
        host.over(drag, host.point(setup, 0.1))
        try save(host, "between")
    }
    context.check("pictures drawn", saved == 10)
}
