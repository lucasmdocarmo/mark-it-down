import AppKit
import MarkITDownCore

/// A window with nothing but a tab bar, which does with real strips what the app's window does with documents.
@MainActor final class TabHost {
    let id = UUID()
    let bar: TabBarView
    private(set) var strip = TabStrip()
    private(set) var changed: Set<FileID> = []
    private(set) var actions: [TabAction] = []
    /// What the bar put on the pasteboard of the drags it started.
    private(set) var started: [NSPasteboard] = []
    let window: QuietWindow
    /// Where the bar believes the pointer to be, on the screen. The owner's own is none of its business.
    var pointer = TabHost.away
    static let away = NSPoint(x: -9000, y: -9000)
    private let desk: TabDesk

    init(on desk: TabDesk, width: CGFloat = 1100, height: CGFloat = 640) {
        self.desk = desk
        bar = TabBarView(windowID: id)
        window = QuietWindow(contentRect: NSRect(x: 80, y: 80, width: width, height: height),
                             styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = window.contentView!
        bar.frame = NSRect(x: 0, y: height - TabBarView.height, width: width, height: TabBarView.height)
        bar.autoresizingMask = [.width, .minYMargin]
        content.addSubview(bar)
        bar.reducesMotion = { true }
        bar.pointer = { [unowned self] in pointer }
        bar.onAction = { [unowned self] action in
            actions.append(action)
            apply(action)
        }
        bar.beginSession = { [unowned self] _, item, _ in
            let pasteboard = NSPasteboard.withUniqueName()
            pasteboard.writeObjects([item.item as! NSPasteboardItem])
            started.append(pasteboard)
        }
        desk.hosts[id] = self
        window.orderBack(nil)
    }

    func set(_ changed: Set<FileID>? = nil, _ change: (inout TabStrip) -> Void = { _ in }) {
        change(&strip)
        if let changed { self.changed = changed }
        bar.show(strip, changed: self.changed)
    }

    func item(_ file: FileID) -> TabItem { strip.items.first { $0.files.contains(file) }! }

    /// The files of each tab.
    var layout: [[FileID]] { strip.items.map(\.files) }

    private func apply(_ action: TabAction) {
        set { strip in
            switch action {
            case .select(let id): strip.select(id)
            case .selectFile(let file): strip.select(file: file)
            case .makePermanent(let file): strip.makePermanent(file)
            case .close(let file): strip.close(file: file)
            case .closePile(let id): strip.close(item: id)
            case .closeOthers(let id): strip.closeOthers(than: id)
            case .closeAll: strip.closeAll()
            case .move(let id, let before): strip.move(item: id, before: before)
            case .setPinned(let id, let pinned): strip.setPinned(id, pinned)
            case .pile(let id, let onto): strip.pile(item: id, onto: onto)
            case .pileFile(let file, let onto): strip.pile(file: file, onto: onto)
            case .pileFolder(let file): strip.pileFolder(of: file)
            case .pullOut(let file, let before): strip.pull(file: file, before: before)
            case .unpile(let id): strip.unpile(id)
            case .namePile(let id, let name): strip.name(id, name)
            case .receive(let payload, let target): receive(payload, at: target, into: &strip)
            case .copyPath, .showInFinder, .dropOnDesktop: break
            }
        }
    }

    private func receive(_ payload: TabPayload, at target: DropTarget, into strip: inout TabStrip) {
        var files: [FileID], front: FileID
        switch payload {
        case .item(let window, let id):
            guard let source = desk.hosts[window], let item = source.strip.items.first(where: { $0.id == id }) else { return }
            (files, front) = (item.files, item.front)
            source.set { $0.close(item: id) }
        case .file(let window, let file):
            (files, front) = ([file], file)
            if let window { desk.hosts[window]?.set { $0.close(file: file) } }
        }
        strip.open(front, permanent: true)
        var home = strip.active!
        switch target {
        case .onto(let other):
            strip.pile(item: home, onto: other)
            home = other
        case .between(let before): strip.move(item: home, before: before)
        }
        for file in files where file != front { strip.pile(file: file, onto: home) }
        strip.select(file: front)
    }

    // MARK: The mouse

    func tab(_ file: FileID) -> NSRect { bar.frame(ofItem: item(file).id)! }

    /// A point on the file's tab, `fraction` of the way across.
    func point(_ file: FileID, _ fraction: CGFloat = 0.5) -> NSPoint {
        let tab = tab(file)
        return NSPoint(x: tab.minX + tab.width * fraction, y: tab.midY + 5)
    }

    func view(at point: NSPoint) -> NSView? { window.contentView!.hitTest(bar.convert(point, to: nil)) }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1) -> NSEvent {
        event(type, bar.convert(point, to: nil), in: window, clicks: clicks)
    }

    func click(_ point: NSPoint, count: Int = 1) {
        let target = view(at: point)
        for click in 1...count {
            target?.mouseDown(with: mouse(.leftMouseDown, point, clicks: click))
            target?.mouseUp(with: mouse(.leftMouseUp, point, clicks: click))
        }
    }

    func enter(_ file: FileID) {
        pointer = window.convertPoint(toScreen: bar.convert(point(file), to: nil))
        view(at: point(file))?.mouseEntered(with: crossing(.mouseEntered))
    }

    func leave(_ file: FileID) {
        pointer = Self.away
        view(at: point(file))?.mouseExited(with: crossing(.mouseExited))
    }

    /// As it really happens: they overlap, so the list is entered first.
    func goToList(from file: FileID) {
        enterList()
        view(at: point(file))?.mouseExited(with: crossing(.mouseExited))
    }

    private func crossing(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    // MARK: The list

    var list: PileListPanel? { bar.list }
    var listed: [String] {
        list?.rows.map { row in if case .file(let file) = row.entry { file.name } else { "Unpile All" } } ?? []
    }

    func enterList() {
        if let list { pointer = NSPoint(x: list.frame.midX, y: list.frame.midY) }
        list?.contentView?.mouseEntered(with: crossing(.mouseEntered))
    }

    func leaveList() {
        pointer = Self.away
        list?.contentView?.mouseExited(with: crossing(.mouseExited))
    }

    func clickRow(_ index: Int, fromRight: CGFloat? = nil, meanwhile: () -> Void = {}) {
        guard let list else { return }
        let (row, point) = rowPoint(index, fromRight: fromRight)
        // Through the panel, so that a row which something covers doesn't pass.
        guard list.contentView?.hitTest(point) === row else { return }
        pointer = list.convertPoint(toScreen: point)
        clickListAtPointer(meanwhile: meanwhile)
    }

    func clickListAtPointer(meanwhile: () -> Void = {}) {
        guard let list, let target = list.contentView?.hitTest(list.convertPoint(fromScreen: pointer)) else { return }
        target.mouseDown(with: event(.leftMouseDown, list.convertPoint(fromScreen: pointer), in: list))
        meanwhile()
        // As the system does: the release goes to the view that got the press, if it is still there.
        guard target.window != nil else { return }
        target.mouseUp(with: event(.leftMouseUp, list.convertPoint(fromScreen: pointer), in: list))
    }

    private func rowPoint(_ index: Int, fromRight: CGFloat?) -> (ListRow, NSPoint) {
        let row = list!.rows[index]
        return (row, row.convert(NSPoint(x: fromRight.map { row.bounds.maxX - $0 } ?? 50, y: row.bounds.midY), to: nil))
    }

    // MARK: Dragging

    /// Presses and pulls until the bar starts a drag, and gives what it carries.
    func drag(from point: NSPoint) -> NSPasteboard? {
        let count = started.count, target = view(at: point)
        target?.mouseDown(with: mouse(.leftMouseDown, point))
        target?.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: point.x + 2, y: point.y)))
        guard started.count == count else { return nil }
        target?.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: point.x + 9, y: point.y)))
        guard started.count == count + 1 else { return nil }
        bar.dragBegan()
        return started.last
    }

    func dragRow(_ index: Int) -> NSPasteboard? {
        guard let list else { return nil }
        let count = started.count, (row, point) = rowPoint(index, fromRight: nil)
        row.mouseDown(with: event(.leftMouseDown, point, in: list))
        row.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: point.x, y: point.y - 9), in: list))
        guard started.count == count + 1 else { return nil }
        bar.dragBegan()
        return started.last
    }

    @discardableResult func over(_ pasteboard: NSPasteboard?, _ point: NSPoint) -> NSDragOperation {
        guard let pasteboard else { return [] }
        return bar.draggingEntered(FakeDrag(pasteboard, at: bar.convert(point, to: nil), in: window))
    }

    /// Lets go of what `source` started over this bar.
    @discardableResult func drop(_ pasteboard: NSPasteboard?, _ point: NSPoint, from source: TabHost? = nil) -> Bool {
        guard let pasteboard else { return false }
        let info = FakeDrag(pasteboard, at: bar.convert(point, to: nil), in: window)
        let operation = bar.draggingEntered(info)
        let done = operation != [] && bar.performDragOperation(info)
        bar.draggingEnded(info)
        let screen = window.convertPoint(toScreen: bar.convert(point, to: nil))
        (source ?? self).bar.dragFinished(at: screen, operation: done ? operation : [], cancelled: false)
        return done
    }

    // MARK: Keys

    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }

    func choose(_ title: String, on file: FileID) {
        let point = point(file)
        guard let menu = view(at: point)?.menu(for: mouse(.rightMouseDown, point)) else { return }
        let index = menu.indexOfItem(withTitle: title)
        if index >= 0, menu.item(at: index)!.isEnabled { menu.performActionForItem(at: index) }
    }

    // MARK: Pictures

    /// The bar with its list, drawn by the views themselves.
    func picture(height: CGFloat) -> NSBitmapImageRep {
        let width = window.frame.width
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: Int(height) * 2,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.textBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
        }
        bar.picture.draw(in: NSRect(x: 0, y: height - TabBarView.height, width: width, height: TabBarView.height))
        if let list, let card = list.contentView {
            let place = window.convertFromScreen(list.frame)
            card.picture.draw(in: place.offsetBy(dx: 0, dy: height - window.frame.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return image
    }
}

@MainActor final class TabDesk {
    var hosts: [UUID: TabHost] = [:]

    func close() {
        for host in hosts.values {
            host.bar.closeList()
            host.started.forEach { $0.releaseGlobally() }
            host.window.close()
        }
        hosts = [:]
    }
}

/// Never takes the keyboard, and only counts the times it was asked to move.
final class QuietWindow: NSWindow {
    private(set) var moves = 0
    var openSheet: NSWindow?
    override var attachedSheet: NSWindow? { openSheet }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func performDrag(with event: NSEvent) { moves += 1 }
}

@MainActor private func event(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                       context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
}

/// NSEvent has no way to make a middle click for a window.
final class MiddleClick: NSEvent {
    private let point: NSPoint
    init(_ point: NSPoint) {
        self.point = point
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("not from a nib") }
    override var type: NSEvent.EventType { .otherMouseUp }
    override var buttonNumber: Int { 2 }
    override var locationInWindow: NSPoint { point }
}

@MainActor private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?

    init(_ pasteboard: NSPasteboard, at point: NSPoint, in window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingLocation = point
        draggingDestinationWindow = window
    }

    let draggingSourceOperationMask = NSDragOperation.move
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
