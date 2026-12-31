import AppKit

/// Puts the sidebar beside or over the page, after `LayoutMode`, and shows the folder menu.
@MainActor final class SidebarContainer: NSView {
    let sidebar: SidebarView
    let content: NSView
    /// The margin beside the text and the word count follow from this.
    var onModeChange: ((LayoutMode) -> Void)?
    /// The owner dragged the edge, or hid or showed a docked sidebar.
    var onSidebarChange: ((_ width: CGFloat, _ hiddenByUser: Bool?) -> Void)?
    /// Gets the keyboard back from the sidebar and the menu. The page, unless something in it is named here.
    weak var keyboardTarget: NSView?
    /// Replaced by the tests.
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private(set) var mode: LayoutMode
    private var isSummoned = false
    private let edge = SidebarEdge()
    private let pageCover = ClickCatcher()
    private let menuCover = ClickCatcher()
    private weak var focusBeforeMenu: NSResponder?
    /// Counts up whenever the sidebar comes or goes, so that a late end of an earlier slide does nothing.
    private var slides = 0
    private static let slideTime = 0.2

    var sidebarWidth: CGFloat { didSet { arrange() } }
    /// The owner's lasting choice for a wide window; nil when they made none.
    var hiddenByUser: Bool? { didSet { arrange() } }

    /// Whether other panes stand beside it.
    var isSplit = false { didSet { if isSplit != oldValue { arrange() } } }
    private var canDock: Bool {
        LayoutMode.canDock(width: bounds.width, sidebarWidth: clamped(sidebarWidth), isSplit: isSplit)
    }

    init(sidebar: SidebarView, content: NSView, sidebarWidth: CGFloat = 240, hiddenByUser: Bool? = nil) {
        self.sidebar = sidebar
        self.content = content
        self.sidebarWidth = sidebarWidth
        self.hiddenByUser = hiddenByUser
        mode = .of(width: 0, sidebarWidth: sidebarWidth, hiddenByUser: hiddenByUser, summoned: false)
        super.init(frame: .zero)

        sidebar.wantsLayer = true
        sidebar.isHidden = true
        pageCover.isHidden = true
        menuCover.isHidden = true
        sidebar.folderMenu.isHidden = true
        [content, pageCover, sidebar, edge, menuCover, sidebar.folderMenu].forEach(addSubview)

        pageCover.onClick = { [unowned self] in dismissSidebar() }
        menuCover.onClick = { [unowned self] in closeFolderMenu() }
        sidebar.onFolderButton = { [unowned self] in toggleFolderMenu() }
        sidebar.onEscape = { [unowned self] in dismissSidebar() }
        sidebar.onPick = { [unowned self] permanent in dismissSidebar(awaitingSecondClick: !permanent) }
        sidebar.folderMenu.onClose = { [unowned self] in closeFolderMenu() }
        sidebar.folderMenu.onResize = { [unowned self] in placeMenu() }
        edge.onDrag = { [unowned self] in self.sidebarWidth = clamped($0) }
        edge.onDragEnd = { [unowned self] in onSidebarChange?(self.sidebarWidth, self.hiddenByUser) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        arrange()
    }

    // MARK: Commands

    /// ⌃⌘S and the button.
    func toggleSidebar() {
        // It would give the keyboard back to a tree that is hidden by then.
        closeFolderMenu()
        if canDock {
            hiddenByUser = mode.sidebar != .hidden
            onSidebarChange?(sidebarWidth, hiddenByUser)
        } else if isSummoned {
            dismissSidebar()
        } else {
            isSummoned = true
            arrange()
            window?.makeFirstResponder(sidebar.tree.outline)
        }
    }

    /// ⌃⌘O and the folder's name. Works while the sidebar is hidden, too.
    func toggleFolderMenu() {
        guard sidebar.folderMenu.isHidden else { return closeFolderMenu() }
        focusBeforeMenu = window?.firstResponder
        sidebar.folderMenu.isHidden = false
        menuCover.isHidden = false
        sidebar.folderMenu.start()
        placeMenu()
    }

    var showsFolderMenu: Bool { !sidebar.folderMenu.isHidden }

    /// For a click beside this view: the menu goes, and the sidebar if it lies over the page.
    func dismissOverlays() {
        closeFolderMenu()
        dismissSidebar()
    }

    private func closeFolderMenu() {
        guard showsFolderMenu else { return }
        sidebar.folderMenu.isHidden = true
        menuCover.isHidden = true
        window?.makeFirstResponder(focusBeforeMenu ?? keyboardTarget ?? content)
    }

    /// Only one that lies over the page.
    private func dismissSidebar(awaitingSecondClick: Bool = false) {
        guard isSummoned else {
            // The second click came while the sidebar was already gone to the eye.
            if !awaitingSecondClick, mode.sidebar == .hidden { finishHiding() }
            return
        }
        isSummoned = false
        arrange(awaitingSecondClick: awaitingSecondClick)
    }

    // MARK: Layout

    private func clamped(_ width: CGFloat) -> CGFloat {
        min(max(width, LayoutMode.sidebarWidths.lowerBound), LayoutMode.sidebarWidths.upperBound)
    }

    private func arrange(awaitingSecondClick: Bool = false) {
        // Or it would lie over the page the next time the window gets narrow.
        if canDock { isSummoned = false }
        let old = mode
        mode = .of(width: bounds.width, sidebarWidth: sidebarWidth, hiddenByUser: hiddenByUser, summoned: isSummoned,
                   isSplit: isSplit)

        var page = bounds
        // Over the page it leaves some of the page to click on.
        var width = min(clamped(sidebarWidth), max(bounds.width - 80, 0))
        if case .docked(let docked) = mode.sidebar {
            width = docked
            page.origin.x = docked
            page.size.width -= docked
        }
        content.frame = page
        pageCover.frame = bounds
        menuCover.frame = bounds
        pageCover.isHidden = mode.sidebar != .overlay
        sidebar.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        edge.isHidden = page.minX == 0
        edge.frame = NSRect(x: width - 4, y: 0, width: 8, height: bounds.height)
        edge.width = width
        placeMenu()

        if mode.sidebar != old.sidebar {
            switch mode.sidebar {
            case .docked: showSidebar(sliding: false)
            case .overlay: showSidebar(sliding: true)
            case .hidden: hideSidebar(sliding: old.sidebar == .overlay, awaitingSecondClick: awaitingSecondClick)
            }
        }
        if mode != old { onModeChange?(mode) }
    }

    private func placeMenu() {
        let menu = sidebar.folderMenu
        guard !menu.isHidden else { return }
        let top: CGFloat = mode.sidebar == .hidden ? 8 : 40
        menu.frame = NSRect(x: 8, y: top, width: min(300, bounds.width - 16),
                            height: min(menu.fittingHeight, max(bounds.height - top - 8, 0)))
        menu.needsDisplay = true
    }

    // MARK: Coming and going

    private func showSidebar(sliding: Bool) {
        slides += 1
        sidebar.layer?.removeAnimation(forKey: "slide")
        sidebar.alphaValue = 1
        sidebar.isHidden = false
        if sliding, !reducesMotion() { slide(from: -sidebar.frame.width, to: 0) }
    }

    /// The sidebar is gone to the eye at once or after its slide. When it was a click that closed it, it stays there
    /// unseen for as long as a second click may follow, which would hit the page otherwise.
    private func hideSidebar(sliding: Bool, awaitingSecondClick: Bool) {
        slides += 1
        if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: sidebar) {
            window?.makeFirstResponder(keyboardTarget ?? content)
        }
        let slides = sliding && !reducesMotion()
        let wait = max(slides ? Self.slideTime : 0, awaitingSecondClick ? NSEvent.doubleClickInterval : 0)
        guard wait > 0 else { return finishHiding() }
        if slides { slide(from: 0, to: -sidebar.frame.width) } else { sidebar.alphaValue = 0 }
        let number = self.slides
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.slides == number else { return }
            finishHiding()
        }
    }

    private func finishHiding() {
        slides += 1
        sidebar.isHidden = true
        sidebar.alphaValue = 1
        sidebar.layer?.removeAnimation(forKey: "slide")
    }

    private func slide(from start: CGFloat, to end: CGFloat) {
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = start
        animation.toValue = end
        animation.duration = Self.slideTime
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // It stays out until it is hidden.
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = end == 0
        sidebar.layer?.add(animation, forKey: "slide")
    }
}

/// Takes clicks beside what lies over the page.
@MainActor private final class ClickCatcher: NSView {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Or the text pointer of the page below would show through.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// The docked sidebar's edge, wide enough to grab.
@MainActor final class SidebarEdge: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?
    var width: CGFloat = 0 { didSet { window?.invalidateCursorRects(for: self) } }
    private var grabbed: (x: CGFloat, width: CGFloat)?

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Sidebar width")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func accessibilityValue() -> Any? { Int(width) }
    override func accessibilityPerformIncrement() -> Bool { step(20) }
    override func accessibilityPerformDecrement() -> Bool { step(-20) }

    private func step(_ change: CGFloat) -> Bool {
        onDrag?(width + change)
        onDragEnd?()
        return true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) { grabbed = (event.locationInWindow.x, width) }

    override func mouseDragged(with event: NSEvent) {
        guard let grabbed else { return }
        onDrag?(grabbed.width + event.locationInWindow.x - grabbed.x)
    }

    override func mouseUp(with event: NSEvent) {
        guard let grabbed else { return }
        self.grabbed = nil
        if width != grabbed.width { onDragEnd?() }
    }
}
