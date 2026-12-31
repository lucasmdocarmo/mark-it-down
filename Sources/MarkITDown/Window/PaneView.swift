import AppKit
import MarkITDownCore

/// What fills a window: one to three panes side by side. To the session each pane is a window of its own, with its own
/// tabs and page. The first one also has the sidebar, which works for the pane in use.
@MainActor final class PaneView: NSSplitView, NSSplitViewDelegate {
    static let most = 3

    private(set) var panes: [WindowController] = []
    private weak var lastUsed: WindowController?
    /// The pane that commands, the sidebar and the outline are for.
    var focused: WindowController? { lastUsed ?? panes.first }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        isVertical = true
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override var dividerColor: NSColor { .separatorColor }

    // MARK: - Panes

    func add(_ pane: WindowController) {
        let sidebar = sidebarWidth
        panes.append(pane)
        addSubview(pane.content)
        countChanged(sidebar)
    }

    func remove(_ pane: WindowController) {
        let sidebar = sidebarWidth
        panes.removeAll { $0 === pane }
        pane.content.removeFromSuperview()
        if lastUsed === pane { lastUsed = nil }
        guard let first = panes.first else { return }
        if lastUsed == nil { focus(first) }
        countChanged(sidebar)
    }

    private var sidebarWidth: CGFloat {
        if case .docked(let width) = panes.first?.container.mode.sidebar { width } else { 0 }
    }

    private func countChanged(_ sidebar: CGFloat) {
        if let window {
            let least = max(LayoutMode.smallestWindow.width, LayoutMode.smallestPane * CGFloat(panes.count))
            (window as? AppWindow)?.setSmallest(width: least)
            if window.frame.width < least {
                window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: least, height: window.frame.height)), display: true)
            }
        }
        panes.forEach { $0.container.isSplit = panes.count > 1 }
        spread(sidebar)
        showFocus()
    }

    /// Gives every page the same width.
    private func spread(_ sidebar: CGFloat) {
        let count = CGFloat(panes.count)
        let free = bounds.width - dividerThickness * (count - 1)
        // Without room for it the sidebar goes by itself.
        let sidebar = free - sidebar >= LayoutMode.smallestPane * count ? sidebar : 0
        var x: CGFloat = 0
        for (i, pane) in panes.enumerated() {
            let width = (free - sidebar) / count + (i == 0 ? sidebar : 0)
            pane.content.frame = NSRect(x: x, y: 0, width: width, height: bounds.height)
            x += width + dividerThickness
        }
        adjustSubviews()
    }

    // MARK: - The pane in use

    func focus(_ pane: WindowController) {
        guard focused !== pane || lastUsed == nil, panes.contains(where: { $0 === pane }) else { return }
        lastUsed = pane
        // Commands of the menu bar come to the window's delegate.
        window?.delegate = pane
        window?.nextResponder = pane
        panes[0].container.keyboardTarget = pane.web
        pane.app.use(pane.id)
        // Or typing would still go to the other pane.
        if let view = window?.firstResponder as? NSView,
           panes.contains(where: { $0 !== pane && view.isDescendant(of: $0.content.pageArea) }) {
            window?.makeFirstResponder(pane.fileInPage == nil ? nil : pane.web)
        }
        showFocus()
        pane.show()
        pane.showOwnOutline()
    }

    /// For a press at this point of the window. One in the sidebar is for the pane in use.
    func focus(at point: NSPoint) {
        guard panes.count > 1 else { return }
        func isIn(_ view: NSView) -> Bool { !view.isHidden && view.bounds.contains(view.convert(point, from: nil)) }
        let sidebar = panes[0].sidebar
        if let pane = panes.first(where: { isIn($0.bar) }) { return focus(pane) }
        guard !isIn(sidebar), !isIn(sidebar.folderMenu) else { return }
        if let pane = panes.first(where: { isIn($0.content) }) { focus(pane) }
    }

    /// The keyboard went to this view.
    func focus(holding view: NSView) {
        guard panes.count > 1 else { return }
        if let pane = panes.first(where: { view.isDescendant(of: $0.content.pageArea) }) { focus(pane) }
    }

    private func showFocus() {
        for pane in panes { pane.bar.alphaValue = panes.count == 1 || pane === focused ? 1 : 0.55 }
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        subviews[i].frame.minX + LayoutMode.smallestPane
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt i: Int) -> CGFloat {
        subviews[i + 1].frame.maxX - LayoutMode.smallestPane - dividerThickness
    }
}

// MARK: - The right-click menu of the bar

extension WindowController {
    /// What the menu of the bar offers besides what concerns a tab. `tab` is nil for a click beside the tabs.
    func menuItems(for tab: TabItem?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        func add(_ title: String, _ action: Selector, tag: Int = 0, _ object: Any? = nil, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.representedObject = object
            item.isEnabled = enabled
            items.append(item)
        }
        let all = panes.panes
        if let tab {
            for (i, pane) in all.enumerated() where pane !== self {
                let name = i == 0 ? "Left" : i == all.count - 1 ? "Right" : "Middle"
                add("Move to \(name) Pane", #selector(moveToPane), tag: i, tab.id)
            }
            if all.count < PaneView.most, (strip?.items.count ?? 0) > 1 {
                add("Move to New Pane", #selector(moveToPane), tag: all.count, tab.id)
            }
            if !items.isEmpty { items.append(.separator()) }
        }
        for (count, title) in Self.splits {
            add(title, #selector(splitWindow), tag: count, enabled: count > 1 || all.count > 1)
            items.last?.state = count > 1 && count == all.count ? .on : .off
        }
        items.append(.separator())
        add("New File…", #selector(newFile))
        add("Open Folder…", #selector(openFolder))
        let others = NSMenuItem(title: "Open in New Window", action: nil, keyEquivalent: "")
        others.submenu = folderMenu()
        items.append(others)
        return items
    }

    static let splits = [(2, "Split in Two"), (3, "Split in Three"), (1, "No Split")]

    /// Favorites, then the folders used last.
    private func folderMenu() -> NSMenu {
        let menu = NSMenu(), session = app.session
        func add(_ folder: FileID) {
            let item = menu.addItem(withTitle: folder.url.lastPathComponent, action: #selector(openInNewWindow), keyEquivalent: "")
            item.target = self
            item.representedObject = folder
            item.toolTip = folder.path
        }
        session.favorites.forEach(add)
        if !session.favorites.isEmpty { menu.addItem(.separator()) }
        session.recents.filter { !session.favorites.contains($0) }.prefix(10).forEach(add)
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Choose Folder…", action: #selector(openFolderInNewWindow), keyEquivalent: "").target = self
        return menu
    }

    /// The tag says how many panes.
    @objc func splitWindow(_ sender: NSMenuItem) { app.split(id, into: sender.tag) }

    /// The tag says which pane. One more than there are makes a new one.
    @objc private func moveToPane(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? UUID else { return }
        if sender.tag == panes.panes.count { app.split(id, into: sender.tag + 1) }
        guard panes.panes.indices.contains(sender.tag) else { return }
        app.receive(.item(window: id, tab), at: .between(before: nil), in: panes.panes[sender.tag].id)
    }

    @objc private func openInNewWindow(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? FileID { app.openFolder(folder.url, in: id, inNewWindow: true) }
    }
}

extension AppSession {
    /// Puts all tabs of a pane behind those of another, in every folder. Nothing changes if that one lacks a folder.
    mutating func gather(_ pane: UUID, into other: UUID) {
        guard let from = windows.first(where: { $0.id == pane }), let to = windows.first(where: { $0.id == other }),
              from.workspaces.keys.allSatisfy({ to.workspaces[$0] != nil }) else { return }
        // All of them first: a file can have a tab in two folders, and may be open in one window only.
        for (folder, workspace) in from.workspaces {
            changeStrip(pane, folder: folder) { strip in workspace.strip.items.flatMap(\.files).forEach { strip.close(file: $0) } }
        }
        for (folder, workspace) in from.workspaces {
            let active = to.workspaces[folder]?.strip.activeFile
            changeStrip(other, folder: folder) { strip in
                for item in workspace.strip.items {
                    strip.place(item.files, front: item.front, name: item.pileName, at: .between(before: nil))
                }
                if let active = active ?? workspace.strip.activeFile { strip.select(file: active) }
            }
            for (file, view) in workspace.views { setView(view, for: file, in: other, folder: folder) }
        }
    }
}
