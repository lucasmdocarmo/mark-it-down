import AppKit

/// A window whose tabs stand in its title bar.
final class AppWindow: NSWindow {
    /// Told of every press before the view under it is.
    var onMouseDown: (NSEvent) -> Void = { _ in }
    /// Gets every event first. True for one that ends there.
    var onEvent: (NSEvent) -> Bool = { _ in false }
    /// Told which view got the keyboard.
    var onKeyboard: (NSView) -> Void = { _ in }

    convenience init(contentRect: NSRect) {
        self.init(contentRect: contentRect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                  backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        // An empty one makes the title bar as high as the tabs, with the window's buttons in its middle.
        toolbar = NSToolbar()
        toolbarStyle = .unifiedCompact
        titlebarSeparatorStyle = .none
        // The app has tabs of its own.
        tabbingMode = .disallowed
        setSmallest(width: LayoutMode.smallestWindow.width)
    }

    func setSmallest(width: CGFloat) {
        let smallest = NSSize(width: width, height: LayoutMode.smallestWindow.height)
        minSize = smallest
        // AppKit adds what the toolbar adds to the title bar, though the content lies under both.
        minSize.height = smallest.height - (minSize.height - smallest.height)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let isDone = super.makeFirstResponder(responder)
        if isDone, let view = responder as? NSView { onKeyboard(view) }
        return isDone
    }

    override func sendEvent(_ event: NSEvent) {
        if onEvent(event) { return }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { onMouseDown(event) }
        super.sendEvent(event)
    }
}

/// The tab bar over the sidebar and the page. Files, folders and tabs of other panes can be dropped anywhere on it.
@MainActor final class WindowContent: NSView {
    private let bar: TabBarView
    private let container: SidebarContainer
    let sidebarButton = NSButton()
    var onFiles: ([URL]) -> Void = { _ in }
    var onTab: (TabPayload) -> Void = { _ in }
    /// Only the first pane has the window's buttons and the sidebar.
    private let isFirst: Bool
    var pageArea: NSView { container.content }
    /// Whether the window's own buttons are in its corner, as they are but for a full screen.
    var hasButtons = true { didSet { arrange() } }

    init(bar: TabBarView, container: SidebarContainer, isFirst: Bool = true) {
        self.isFirst = isFirst
        self.bar = bar
        self.container = container
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        sidebarButton.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: nil)
        sidebarButton.isBordered = false
        sidebarButton.contentTintColor = .secondaryLabelColor
        sidebarButton.refusesFirstResponder = true
        sidebarButton.toolTip = "Show or Hide the Sidebar"
        sidebarButton.setAccessibilityLabel("Show or hide the sidebar")
        [container, bar, sidebarButton].forEach(addSubview)
        sidebarButton.isHidden = !isFirst
        registerForDraggedTypes([.fileURL, TabPayload.type])
        arrange()
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
    }

    private func arrange() {
        let start: CGFloat = hasButtons ? 76 : 8, top = TabBarView.height
        sidebarButton.frame = NSRect(x: start, y: 0, width: 28, height: top - 2)
        bar.leadingInset = isFirst ? start + 34 : 8
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        container.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if tab(in: sender) != nil { return .move }
        return SidebarView.files(on: sender.draggingPasteboard).isEmpty ? [] : .generic
    }

    /// One of another pane or window.
    private func tab(in sender: any NSDraggingInfo) -> TabPayload? {
        let payload = TabPayload(sender.draggingPasteboard.data(forType: TabPayload.type))
        switch payload {
        case .item(let window, _) where window != bar.windowID, .file(let window?, _) where window != bar.windowID: return payload
        default: return nil
        }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let tab = tab(in: sender) {
            onTab(tab)
            return true
        }
        let files = SidebarView.files(on: sender.draggingPasteboard)
        if !files.isEmpty { onFiles(files) }
        return !files.isEmpty
    }
}
