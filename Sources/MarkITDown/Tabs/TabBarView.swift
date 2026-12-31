import AppKit
import MarkITDownCore

/// What the user asks for. The bar changes nothing itself: the owner applies it and shows the new strip.
enum TabAction: Equatable {
    case select(UUID), selectFile(FileID), makePermanent(FileID)
    case close(FileID), closePile(UUID), closeOthers(UUID), closeAll
    case move(item: UUID, before: UUID?), setPinned(UUID, Bool)
    case pile(item: UUID, onto: UUID), pileFile(FileID, onto: UUID), pileFolder(FileID)
    case pullOut(FileID, before: UUID?), unpile(UUID), namePile(UUID, String?)
    case copyPath(FileID), showInFinder(FileID)
    /// Something from another window or from the folder tree was dropped here. The payload names the window it
    /// leaves, which may be gone by now.
    case receive(TabPayload, at: DropTarget)
    /// A tab or file of this window was dropped outside every window, at a point on the screen.
    case dropOnDesktop(TabPayload, at: NSPoint)
}

final class TabBarView: NSView {
    static let height: CGFloat = 40
    private static let closeLists = Notification.Name("local.markitdown.closeTabLists")

    let windowID: UUID
    var onAction: (TabAction) -> Void = { _ in }
    /// What the owner of the bar adds to the right-click menu of a tab, or of the bar itself.
    var moreItems: (TabItem?) -> [NSMenuItem] = { _ in [] }
    /// Kept free on the left for the window's buttons and whatever else stands there.
    var leadingInset: CGFloat { didSet { arrange() } }

    private(set) var strip = TabStrip()
    private var changed: Set<FileID> = []

    private let tabs = FlippedView()
    private var views: [UUID: TabView] = [:]
    let dropMark: NSView = DropMark()
    let moreButton = NSButton()
    private(set) var scrollOffset: CGFloat = 0
    private var contentWidth: CGFloat = 0

    private(set) var list: PileListPanel?
    private var listed = Listed.everything
    private var hoverTimer: Timer?
    /// What the pointer rests on that opens the list or keeps it open.
    private var hovered: Hovered?
    private var monitor: Any?

    /// What is being dragged out of this bar or its list.
    var dragged: TabPayload?
    var dropTarget: DropTarget? { didSet { if dropTarget != oldValue { showDropTarget() } } }

    // A real drag and a sheet need the owner's mouse and keyboard, so the suite puts something else here.
    lazy var beginSession: (NSView, NSDraggingItem, NSEvent) -> Void = { [unowned self] view, item, event in
        view.beginDraggingSession(with: [item], event: event, source: self)
    }
    lazy var askForName: (String?, @escaping (String) -> Void) -> Void = { [unowned self] in askInSheet(current: $0, answer: $1) }
    var reducesMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// On the screen.
    var pointer = { NSEvent.mouseLocation }
    var increasesContrast = { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }

    private enum Listed: Equatable { case pile(UUID), everything }
    private enum Hovered: Equatable { case pile(UUID), list }

    init(windowID: UUID, leadingInset: CGFloat = 78) {
        self.windowID = windowID
        self.leadingInset = leadingInset
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: Self.height))
        tabs.clipsToBounds = true
        dropMark.isHidden = true
        tabs.addSubview(dropMark)
        addSubview(tabs)

        moreButton.title = "»"
        moreButton.font = .systemFont(ofSize: 16)
        moreButton.isBordered = false
        moreButton.refusesFirstResponder = true
        moreButton.toolTip = "All Open Files"
        moreButton.target = self
        moreButton.action = #selector(toggleListOfAll)
        moreButton.setAccessibilityRole(.popUpButton)
        moreButton.setAccessibilityLabel("All open files")
        addSubview(moreButton)

        registerForDraggedTypes([TabPayload.type])
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(redraw), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        // Not only while a list is open: one may be about to open.
        NotificationCenter.default.addObserver(
            self, selector: #selector(closeList), name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(closeList), name: Self.closeLists, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Open files")
        arrange()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    // MARK: Showing a strip

    func show(_ strip: TabStrip, changed: Set<FileID>) {
        self.strip = strip
        self.changed = changed
        let pointerWasOnTab = views.values.contains(where: \.isHovered)
        let shown = strip.items.map { item in
            let view = views[item.id] ?? TabView(item, in: self)
            view.show(item, in: strip, changed: changed)
            return view
        }
        views = Dictionary(uniqueKeysWithValues: shown.map { ($0.item.id, $0) })
        // In the order of the tabs, which is the order VoiceOver reads them in. A view that stays is never taken
        // out, or a press on it would lose its release.
        if tabs.subviews != shown + [dropMark] { tabs.subviews = shown + [dropMark] }
        arrange()
        refreshList()
        refreshHover(pointerWasOnTab)
    }

    /// The system reports the pointer when it moves, not when the tabs or the list move away under it.
    private func refreshHover(_ pointerWasOnTab: Bool) {
        if pointerWasOnTab { views.values.forEach { $0.isHovered = isPointer(on: $0) } }
        let isOnTab: Bool
        switch hovered {
        case nil: return
        case .pile(let id): isOnTab = views[id].map(isPointer) ?? false
        case .list:
            if case .pile(let id) = listed { isOnTab = views[id].map(isPointer) ?? false } else { isOnTab = false }
        }
        if !isOnTab, list?.frame.contains(pointer()) != true { stopHovering() }
    }

    private func isPointer(on tab: TabView) -> Bool {
        guard let window else { return false }
        let seen = convert(tab.body, from: tab).intersection(tabs.frame)
        return window.convertToScreen(convert(seen, to: nil)).contains(pointer())
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        guard newSize != old else { return }
        closeList()
        arrange()
    }

    private func arrange() {
        let items = strip.items.compactMap { views[$0.id] }
        let gaps = TabLayout.gap * CGFloat(max(items.count - 1, 0))
        var room = max(bounds.width - leadingInset - 6, 0)
        let natural = items.map(\.naturalWidth)
        let active = strip.items.firstIndex { $0.id == strip.active }.map { (index: $0, needs: items[$0].nameWidth) }
        func widths() -> [CGFloat] { TabLayout.widths(natural: natural, available: room - gaps, active: active) }
        // Half a point allows for what adding up fractions leaves over.
        let overflows = widths().reduce(gaps, +) > room + 0.5
        moreButton.isHidden = !overflows
        moreButton.frame = NSRect(x: bounds.maxX - 32, y: TabView.top, width: 28, height: bounds.height - TabView.top)
        if overflows { room = max(room - 28, 0) }
        tabs.frame = NSRect(x: leadingInset, y: 0, width: room, height: bounds.height)

        var x: CGFloat = 0
        for (view, width) in zip(items, widths()) {
            // Whole points keep the edges sharp. Rounding both edges, not the width, lets no error add up.
            view.frame = NSRect(x: x.rounded(), y: 0, width: (x + width).rounded() - x.rounded(), height: bounds.height)
            x += width + TabLayout.gap
        }
        contentWidth = items.last?.frame.maxX ?? 0
        scroll(to: scrollOffset, showing: active.map { items[$0.index].frame.minX...items[$0.index].frame.maxX })
        needsDisplay = true
    }

    private func scroll(to offset: CGFloat, showing tab: ClosedRange<CGFloat>? = nil) {
        scrollOffset = TabLayout.scroll(from: offset, showing: tab, visible: tabs.bounds.width, content: contentWidth)
        tabs.setBoundsOrigin(NSPoint(x: scrollOffset, y: 0))
    }

    /// The part of the bar where tabs can be seen.
    var tabArea: NSRect { tabs.frame }

    /// In the bar's own coordinates, scrolling included.
    func frame(ofItem id: UUID) -> NSRect? {
        views[id].map { convert($0.frame, from: tabs) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.chrome.setFill()
        bounds.fill()
        edgeColor.setFill()
        NSRect(x: 0, y: bounds.maxY - hairline, width: bounds.width, height: hairline).fill()
    }

    var edgeColor: NSColor { increasesContrast() ? .labelColor : .separatorColor }

    @objc private func redraw() {
        needsDisplay = true
        views.values.forEach { $0.needsDisplay = true }
    }

    private func showDropTarget() {
        for (id, view) in views { view.isDropTarget = dropTarget == .onto(id) }
        guard case .between(let before) = dropTarget else { return dropMark.isHidden = true }
        let x = before.flatMap { views[$0] }.map { $0.frame.minX - 3.5 } ?? contentWidth + 0.5
        // At either end there is no gap to stand in.
        let shown = tabs.bounds
        dropMark.frame = NSRect(x: max(shown.minX, min(x, shown.maxX - 3)), y: TabView.top - 2,
                                width: 3, height: bounds.height - TabView.top + 2)
        dropMark.isHidden = false
    }

    // MARK: The mouse on the bar itself

    override func mouseDown(with event: NSEvent) {
        closeList()
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        let delta = isSideways ? event.scrollingDeltaX : event.scrollingDeltaY
        guard delta != 0, !moreButton.isHidden else { return }
        closeList()
        scroll(to: scrollOffset - delta * (event.hasPreciseScrollingDeltas ? 1 : 10))
    }

    // MARK: Opening and closing the list by hovering

    /// One timer does for both, since going to a new place always overrules what the last one asked for.
    private func hover(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated(action) }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    func cancelHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    func pointerEntered(_ item: TabItem) {
        guard item.isPile, dragged == nil, dropTarget == nil else { return }
        hovered = .pile(item.id)
        if list != nil, listed == .pile(item.id) { return cancelHover() }
        hover(HoverTiming.open) { [weak self] in
            guard let self, self.window?.attachedSheet == nil,
                  let now = self.strip.items.first(where: { $0.id == item.id }) else { return }
            self.openList(of: now, byKeyboard: false)
        }
    }

    func pointerEnteredList() {
        hovered = .list
        cancelHover()
    }

    func pointerLeft(_ item: TabItem) { pointerLeft(.pile(item.id)) }

    func pointerLeftList() { pointerLeft(.list) }

    /// The list lies a little over its tab, so the pointer enters the one before it leaves the other.
    private func pointerLeft(_ place: Hovered) {
        if let hovered, hovered != place { return }
        stopHovering()
    }

    private func stopHovering() {
        hovered = nil
        cancelHover()
        guard list != nil else { return }
        hover(HoverTiming.close) { [weak self] in
            guard let self else { return }
            // Never from under the pointer, whatever was reported.
            if self.list?.frame.contains(self.pointer()) == true { self.hovered = .list } else { self.closeList() }
        }
    }

    // MARK: The list

    /// For the menu command ⌥⌘↓. False if the active tab is no pile.
    @discardableResult func openPileList() -> Bool {
        guard let pile = strip.items.first(where: { $0.id == strip.active && $0.isPile }) else { return false }
        openList(of: pile, byKeyboard: true)
        return true
    }

    func openList(of pile: TabItem, byKeyboard: Bool) {
        guard pile.isPile, let tab = views[pile.id] else { return }
        // A tab that was scrolled aside would hang its list in the wrong place.
        scroll(to: scrollOffset, showing: tab.frame.minX...tab.frame.maxX)
        open(.pile(pile.id), under: convert(tab.frame, from: tabs), byKeyboard: byKeyboard)
    }

    @objc private func toggleListOfAll() {
        if list != nil, listed == .everything { return closeList() }
        open(.everything, under: moreButton.frame, byKeyboard: false)
    }

    private func open(_ what: Listed, under anchor: NSRect, byKeyboard: Bool) {
        closeList()
        guard let window, dragged == nil else { return }
        listed = what
        let list = PileListPanel(bar: self)
        list.appearance = effectiveAppearance
        self.list = list
        let (files, canUnpile) = contentOfList()
        list.show(files, canUnpile: canUnpile, under: convert(anchor, to: nil), of: window)
        window.addChildWindow(list, ordered: .above)
        if !reducesMotion() { list.fadeIn() }
        if byKeyboard { list.startKeyboard() }

        NotificationCenter.default.addObserver(self, selector: #selector(closeList), name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                // Escape is for a list over any window of the app, not only the key one.
                let isOurs = event.window === self.window || event.keyCode == Key.escape
                return isOurs && self.handleKey(event) ? nil : event
            }
            self.closeListIfOutside(event)
            return event
        }
    }

    /// Clicks on the tabs and on `»` close it, or not, by themselves.
    private func closeListIfOutside(_ event: NSEvent) {
        if event.window === list { return }
        if event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) { return }
        closeList()
    }

    @objc func closeList() {
        cancelHover()
        guard let list else { return }
        self.list = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        list.parent?.removeChildWindow(list)
        list.orderOut(nil)
    }

    private func contentOfList() -> (files: [ListedFile], canUnpile: Bool) {
        var pile: TabItem?
        if case .pile(let id) = listed { pile = strip.items.first { $0.id == id && $0.isPile } }
        let files = pile?.files ?? (listed == .everything ? strip.items.flatMap(\.files) : [])
        let front = pile?.front ?? strip.activeFile
        return (files.map { file in
            let label = strip.label(for: file)
            let folder = label.folder ?? file.url.deletingLastPathComponent().lastPathComponent
            return ListedFile(file: file, name: label.name.onOneLine, folder: folder.onOneLine,
                              isChanged: changed.contains(file), isFront: file == front)
        }, pile != nil)
    }

    /// Closing one file from the list leaves the list open for the next.
    private func refreshList() {
        guard let list, let window else { return }
        let (files, canUnpile) = contentOfList()
        let anchor: NSRect? = switch listed {
        case .pile(let id): frame(ofItem: id)
        case .everything: moreButton.isHidden ? nil : moreButton.frame
        }
        guard !files.isEmpty, let anchor else { return closeList() }
        list.show(files, canUnpile: canUnpile, under: convert(anchor, to: nil), of: window)
    }

    func pick(_ file: FileID) {
        closeList()
        onAction(.selectFile(file))
    }

    func unpileListed() {
        guard case .pile(let id) = listed else { return }
        closeList()
        onAction(.unpile(id))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        closeList()
    }

    // MARK: Keys

    /// True if the key was for the list. While the list is only hovered, all but Escape still goes to the text.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let list else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == Key.escape, modifiers.isEmpty {
            // Only one bar gets to see the key, and which one is chance. So it closes the lists of all.
            NotificationCenter.default.post(name: Self.closeLists, object: nil)
            return true
        }
        guard list.isKeyboardDriven else { return false }
        switch (event.keyCode, modifiers) {
        case (Key.down, []): list.moveSelection(by: 1)
        case (Key.up, []): list.moveSelection(by: -1)
        case (Key.enter, []), (Key.keypadEnter, []): list.pickSelection()
        case (Key.down, [.option, .command]): closeList()
        default:
            closeList()
            return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == Key.down, modifiers == [.option, .command], openPileList() { return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: The right-click menu

    func menu(for item: TabItem) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: TabAction, enabled: Bool = true) {
            let entry = menu.addItem(withTitle: title, action: #selector(choose), keyEquivalent: "")
            entry.target = self
            entry.representedObject = action
            entry.isEnabled = enabled
        }
        let others = strip.items.contains { $0.id != item.id && !$0.isPinned }
        add("Close Others", .closeOthers(item.id), enabled: others)
        add("Close All", .closeAll, enabled: others || !item.isPinned)
        menu.addItem(.separator())
        add(item.isPinned ? "Unpin" : "Pin", .setPinned(item.id, !item.isPinned))
        menu.addItem(.separator())
        add("Copy Path", .copyPath(item.front))
        add("Show in Finder", .showInFinder(item.front))
        if item.isPile {
            menu.addItem(.separator())
            add("Name Pile…", .namePile(item.id, item.pileName))
            add("Unpile All", .unpile(item.id))
            add("Close Pile", .closePile(item.id))
            add("Pile Tabs From This Folder", .pileFolder(item.front))
        }
        let more = moreItems(item)
        if !more.isEmpty { menu.addItem(.separator()) }
        more.forEach(menu.addItem)
        return menu
    }

    /// Beside the tabs.
    override func menu(for event: NSEvent) -> NSMenu? {
        let more = moreItems(nil)
        guard !more.isEmpty else { return nil }
        closeList()
        let menu = NSMenu()
        menu.autoenablesItems = false
        more.forEach(menu.addItem)
        return menu
    }

    @objc private func choose(_ entry: NSMenuItem) {
        guard let action = entry.representedObject as? TabAction else { return }
        guard case .namePile(let id, let current) = action else { return onAction(action) }
        askForName(current) { [weak self] name in
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.onAction(.namePile(id, name.isEmpty ? nil : name))
        }
    }

    private func askInSheet(current: String?, answer: @escaping (String) -> Void) {
        guard let window else { return }
        let field = NSTextField(string: current ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        field.setAccessibilityLabel("Name of the pile")
        let alert = NSAlert()
        alert.messageText = "Name Pile"
        alert.informativeText = "Leave it empty for no name."
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Name")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { answer(field.stringValue) }
        }
    }
}

enum Key {
    static let enter: UInt16 = 36, escape: UInt16 = 53, keypadEnter: UInt16 = 76, down: UInt16 = 125, up: UInt16 = 126
}

/// The line that shows where between two tabs a drop will go.
private final class DropMark: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
