import AppKit
import MarkITDownCore

/// What a drag carries. A nil window means the file is not taken out of a tab: it comes from the folder tree.
enum TabPayload: Codable, Equatable {
    case item(window: UUID, UUID), file(window: UUID?, FileID)

    static let type = NSPasteboard.PasteboardType("local.markitdown.tab")

    /// Any app can write any bytes under our type, so what doesn't decode is nil.
    init?(_ data: Data?) {
        guard let data, let payload = try? JSONDecoder().decode(TabPayload.self, from: data) else { return nil }
        self = payload
    }

    var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        // Identifiers and paths always encode.
        item.setData(try! JSONEncoder().encode(self), forType: Self.type)
        return item
    }
}

enum DropTarget: Equatable {
    case onto(UUID)
    /// Nil means the end.
    case between(before: UUID?)
}

/// The tab bar as the source of a drag.
extension TabBarView: NSDraggingSource {
    func startDrag(_ payload: TabPayload, from view: NSView, event: NSEvent) {
        cancelHover()
        dragged = payload
        let item = NSDraggingItem(pasteboardWriter: payload.pasteboardItem)
        item.setDraggingFrame(view.bounds, contents: view.picture)
        beginSession(view, item, event)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        dragBegan()
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        // Sliding back would hold up the new window that a drop on the desktop makes.
        session.animatesToStartingPositionsOnCancelOrFail = isOverOwnWindow(screenPoint)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Escape ends a drag with the button still down, and that is all that sets it apart from a drop.
        dragFinished(at: screenPoint, operation: operation, cancelled: NSEvent.pressedMouseButtons & 1 != 0)
    }

    /// The row being dragged is in the list, so the list can only go once the session has started.
    func dragBegan() {
        closeList()
    }

    func dragFinished(at screenPoint: NSPoint, operation: NSDragOperation, cancelled: Bool) {
        guard let payload = dragged else { return }
        dragged = nil
        if operation == [], !cancelled, !isOverOwnWindow(screenPoint) {
            onAction(.dropOnDesktop(payload, at: screenPoint))
        }
    }

    private func isOverOwnWindow(_ point: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(point) }
    }
}

/// The tab bar as the target of a drag.
extension TabBarView {
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        closeList()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropTarget = drop(of: sender)?.target
        return dropTarget == nil ? [] : .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropTarget = nil
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropTarget = nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropTarget = nil
        guard let drop = drop(of: sender) else { return false }
        onAction(drop.action)
        return true
    }

    private func drop(of sender: any NSDraggingInfo) -> (target: DropTarget, action: TabAction)? {
        guard let payload = TabPayload(sender.draggingPasteboard.data(forType: TabPayload.type)) else { return nil }
        let target = target(at: convert(sender.draggingLocation, from: nil).x, for: payload)
        return action(for: payload, at: target).map { (target, $0) }
    }

    private func target(at x: CGFloat, for payload: TabPayload) -> DropTarget {
        let frames = strip.items.map { frame(ofItem: $0.id)! }, area = tabArea
        var position = strip.items.count
        if x < area.minX {
            position = frames.firstIndex { $0.maxX > area.minX } ?? 0
        } else if x >= area.maxX {
            // What is scrolled out of sight lies under the window's buttons or `»`, and nobody aims at it there.
            position = (frames.lastIndex { $0.minX < area.maxX } ?? -1) + 1
        } else if let index = frames.firstIndex(where: { x < $0.maxX }) {
            let frame = frames[index]
            let zone = x < frame.minX ? .before : DropZone.at((x - frame.minX) / frame.width)
            if zone == .onto { return .onto(strip.items[index].id) }
            position = zone == .before ? index : index + 1
        }
        // Pinned tabs stay in front of the others, so the mark must not promise a place the strip won't give.
        let pinned = strip.items.count(where: \.isPinned)
        position = isPinned(payload) ? min(position, pinned) : max(position, pinned)
        return .between(before: position < strip.items.count ? strip.items[position].id : nil)
    }

    private func isPinned(_ payload: TabPayload) -> Bool {
        switch payload {
        case .item(windowID, let id): strip.items.contains { $0.id == id && $0.isPinned }
        // Only a lone tab moves as it is. A file pulled out of a pile is a new, unpinned tab.
        case .file(windowID, let file): strip.items.contains { $0.files == [file] && $0.isPinned }
        default: false
        }
    }

    /// Nil when there is nothing to do: a tab on itself, or one that has been closed since.
    private func action(for payload: TabPayload, at target: DropTarget) -> TabAction? {
        switch payload {
        case .item(windowID, let id):
            guard strip.items.contains(where: { $0.id == id }) else { return nil }
            switch target {
            case .onto(id): return nil
            case .onto(let other): return .pile(item: id, onto: other)
            case .between(let before): return .move(item: id, before: before)
            }
        case .file(let window, let file):
            let holder = strip.items.first { $0.files.contains(file) }?.id
            if let holder, target == .onto(holder) { return nil }
            guard window == windowID else { return .receive(payload, at: target) }
            guard holder != nil else { return nil }
            switch target {
            case .onto(let other): return .pileFile(file, onto: other)
            case .between(let before): return .pullOut(file, before: before)
            }
        case .item:
            return .receive(payload, at: target)
        }
    }
}
