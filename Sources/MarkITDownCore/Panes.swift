import Foundation

// The panes of a split window. Each is a window of the session with its own folder and tabs.
extension AppSession {
    /// A new pane at the right end of `first`'s, empty, on the folder that `source` shows. Nil if `source` is no
    /// pane of that window.
    public mutating func addPane(to first: UUID, from source: UUID) -> UUID? {
        guard let host = windows.first(where: { $0.id == first }), source == first || host.panes.contains(source),
              let from = windows.first(where: { $0.id == source }) else { return nil }
        let pane = newWindow(folder: from.current.url)
        setLayout(pane, frame: host.frame, sidebarHidden: nil, sidebarWidth: host.shownSidebarWidth)
        setPanes(first, host.panes + [pane])
        return pane
    }

    /// Puts all tabs of a pane behind those of another, in every folder.
    public mutating func gather(_ pane: UUID, into other: UUID) {
        guard let from = windows.first(where: { $0.id == pane }),
              let to = windows.first(where: { $0.id == other }) else { return }
        // All of them first: a file can have a tab in two folders, and may be open in one window only.
        for (folder, workspace) in from.workspaces {
            changeStrip(pane, folder: folder) { strip in workspace.strip.items.flatMap(\.files).forEach { strip.close(file: $0) } }
        }
        // A folder that the other pane never had comes with its tabs, and can be reached by going back.
        // The one the leaving pane showed is the last, so that it is the first one back.
        if let i = windows.firstIndex(where: { $0.id == other }) {
            for folder in from.foldersByUse.reversed() where to.workspaces[folder] == nil {
                guard let workspace = from.workspaces[folder], !workspace.files.isEmpty else { continue }
                var empty = Workspace(folder: folder)
                empty.expanded = workspace.expanded
                windows[i].workspaces[folder] = empty
                windows[i].history.append(folder)
            }
            windows[i].tidyHistory()
        }
        for (folder, workspace) in from.workspaces {
            let active = to.workspaces[folder]?.strip.activeFile
            changeStrip(other, folder: folder) { strip in
                for item in workspace.strip.items { strip.append(item.files, front: item.front, name: item.pileName) }
                if let active = active ?? workspace.strip.activeFile { strip.select(file: active) }
            }
            for (file, view) in workspace.views { setView(view, for: file, in: other, folder: folder) }
        }
        // A pane with nothing to show takes over what the leaving one showed, or else the tabs it had elsewhere,
        // unless some came into the folder it shows.
        if to.workspaces[to.current]?.files.isEmpty != false {
            let tabbed = from.foldersByUse.filter { from.workspaces[$0]?.files.isEmpty == false }
            if let folder = tabbed.first, folder == from.current || !tabbed.contains(to.current) {
                switchFolder(other, to: folder.url)
            }
        }
    }
}

private extension TabStrip {
    /// Puts files from elsewhere at the end, as one tab. One of them may be open here already.
    mutating func append(_ files: [FileID], front: FileID, name: String?) {
        guard let first = files.first else { return }
        open(first, permanent: true)
        pull(file: first, before: nil)
        guard let home = active else { return }
        for file in files.dropFirst() { pile(file: file, onto: home) }
        select(file: front)
        if let name, let home = active, items.first(where: { $0.id == home })?.pileName == nil { self.name(home, name) }
    }
}
