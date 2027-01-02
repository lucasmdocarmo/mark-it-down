import CoreGraphics
import Foundation

public enum ViewMode: String, Codable, Sendable {
    /// `side` is the contents beside what they become. The editor's page is not told of it.
    case contents, preview, side
}

/// How one file was last looked at. The editor reads and writes it under these names.
public struct ViewState: Codable, Equatable, Sendable {
    public var mode: ViewMode
    public var anchor, head: Int
    /// The line at the top of the view, counted from 0.
    public var topLine: Int
    /// How much of that line is hidden above, from 0 to 1.
    public var topOffset: Double
    public var readOnly: Bool

    public init(mode: ViewMode = .contents, anchor: Int = 0, head: Int = 0, topLine: Int = 0, topOffset: Double = 0,
                readOnly: Bool = false) {
        self.mode = mode
        self.anchor = anchor
        self.head = head
        self.topLine = topLine
        self.topOffset = topOffset
        self.readOnly = readOnly
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        mode = saved.value(.mode, or: mode)
        anchor = saved.value(.anchor, or: anchor)
        head = saved.value(.head, or: head)
        topLine = saved.value(.topLine, or: topLine)
        topOffset = saved.value(.topOffset, or: topOffset)
        readOnly = saved.value(.readOnly, or: readOnly)
        (anchor, head, topLine) = (max(anchor, 0), max(head, 0), max(topLine, 0))
        topOffset = max(topOffset, 0)
    }
}

/// The tabs of one folder in one window, and what goes with them.
public struct Workspace: Codable, Equatable, Sendable {
    public internal(set) var folder: FileID
    public internal(set) var strip = TabStrip()
    /// Of open files only.
    public internal(set) var views: [FileID: ViewState] = [:]
    /// The folders opened in the tree, each as the path of its `FileID`.
    public internal(set) var expanded: Set<String> = []
    /// Nil until the owner set one here; then the window's holds.
    public internal(set) var sidebarWidth: Double?

    init(folder: FileID) {
        self.folder = folder
    }

    var files: [FileID] { strip.items.flatMap(\.files) }

    mutating func pruneViews() {
        let open = Set(files)
        views = views.filter { open.contains($0.key) }
    }

    mutating func close(_ closing: Set<FileID>) {
        for file in files where closing.contains(file) { strip.close(file: file) }
        pruneViews()
    }

    /// Takes over what another workspace of the same folder holds. Where both say something, this one wins,
    /// except about the files in `movedThere`: its view of those is of the file that is there now.
    mutating func join(_ other: Workspace, movedThere: Set<FileID>) {
        strip.join(other.strip)
        views.merge(other.views) { mine, _ in mine }
        views.merge(other.views.filter { movedThere.contains($0.key) }) { _, theirs in theirs }
        expanded.formUnion(other.expanded)
        sidebarWidth = sidebarWidth ?? other.sidebarWidth
        pruneViews()
    }

    /// Returns the new IDs of the open files that moved.
    @discardableResult
    mutating func rename(_ old: FileID, to new: FileID) -> Set<FileID> {
        var arrived: Set<FileID> = []
        for file in files {
            let moved = file.following(old, to: new)
            if moved.path != file.path {
                strip.rename(file, to: moved)
                arrived.insert(moved)
            }
        }
        // A view that moved replaces one left behind under its new name.
        let renamed = views.map { (was: $0.key, now: $0.key.following(old, to: new), state: $0.value) }
        views = Dictionary(renamed.sorted { $0.was.path == $0.now.path && $1.was.path != $1.now.path }
            .map { ($0.now, $0.state) }, uniquingKeysWith: { _, moved in moved })
        folder = folder.following(old, to: new)
        expanded = Set(expanded.map { FileID(path: $0).following(old, to: new) }
            .filter { $0.isBelow(folder) }.map(\.path))
        pruneViews()
        return arrived
    }

    private enum CodingKeys: String, CodingKey { case folder, strip, views, expanded, sidebarWidth }

    private struct View: Codable {
        let file: FileID
        let state: ViewState

        private enum CodingKeys: String, CodingKey { case file }

        init(file: FileID, state: ViewState) {
            self.file = file
            self.state = state
        }

        init(from decoder: Decoder) throws {
            file = try decoder.container(keyedBy: CodingKeys.self).decode(FileID.self, forKey: .file)
            state = try ViewState(from: decoder)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(file, forKey: .file)
            try state.encode(to: encoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self.init(folder: try saved.decode(FileID.self, forKey: .folder))
        strip = saved.value(.strip, or: strip)
        for view in saved.list(.views) as [View] { views[view.file] = view.state }
        expanded = Set((saved.list(.expanded) as [SavedPath]).map(\.id.path))
        sidebarWidth = saved.value(.sidebarWidth, or: sidebarWidth)?.clamped(to: WindowState.sidebarWidths)
        pruneViews()
    }

    /// A path saved as plain text.
    private struct SavedPath: Decodable {
        let id: FileID

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            guard let id = FileID(saved: try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a full path")
            }
            self.id = id
        }
    }

    public func encode(to encoder: Encoder) throws {
        var saved = encoder.container(keyedBy: CodingKeys.self)
        try saved.encode(folder, forKey: .folder)
        try saved.encode(strip, forKey: .strip)
        // Sorted, so that the same workspace is always saved as the same bytes.
        let sorted = views.sorted { $0.key.path < $1.key.path }
        try saved.encode(sorted.map { View(file: $0.key, state: $0.value) }, forKey: .views)
        try saved.encode(expanded.sorted(), forKey: .expanded)
        try saved.encodeIfPresent(sidebarWidth, forKey: .sidebarWidth)
    }
}

/// A window, the folder it shows and every folder it has shown.
public struct WindowState: Identifiable, Codable, Equatable, Sendable {
    public internal(set) var id = UUID()
    public internal(set) var current: FileID
    /// Always has one for `current`.
    public internal(set) var workspaces: [FileID: Workspace] = [:]
    /// The folders shown before, the previous one last. Each once, and never `current`.
    public internal(set) var history: [FileID] = []
    public internal(set) var frame = CGRect.zero
    public internal(set) var sidebarHidden: Bool?
    /// The one set last, in whatever folder.
    public internal(set) var sidebarWidth = 240.0
    public var shownSidebarWidth: Double { workspaces[current]?.sidebarWidth ?? sidebarWidth }

    /// The panes to its right, from left to right, when this is the first one of a split window. Each is a window here, too.
    public internal(set) var panes: [UUID] = []

    static let sidebarWidths = 180.0...400.0

    init(current: FileID) {
        self.current = current
    }

    var files: Set<FileID> { Set(workspaces.values.flatMap(\.files)) }

    /// The shown folder's first, then from the one shown last.
    var foldersByUse: [FileID] {
        let used = [current] + history.reversed()
        return used + workspaces.keys.filter { !used.contains($0) }.sorted { $0.path < $1.path }
    }

    /// Keeps `history` to its rule.
    mutating func tidyHistory() {
        var seen: Set = [current]
        history = history.reversed().filter { seen.insert($0).inserted }.reversed()
    }

    private enum CodingKeys: String, CodingKey {
        case id, current, workspaces, history, frame, sidebarHidden, sidebarWidth, panes
    }

    /// Throws only for a window with no folder to show.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        var held: [FileID: Workspace] = [:]
        for workspace in saved.list(.workspaces) as [Workspace] where held[workspace.folder] == nil {
            held[workspace.folder] = workspace
        }
        let history = saved.list(.history) as [FileID]
        guard let current = saved.value(.current, or: nil as FileID?)
            ?? history.last(where: { held[$0] != nil }) ?? held.keys.min(by: { $0.path < $1.path })
        else {
            throw DecodingError.dataCorruptedError(forKey: .current, in: saved, debugDescription: "No folder to show")
        }
        self.init(current: current)
        id = saved.value(.id, or: id)
        workspaces = held
        if workspaces[current] == nil { workspaces[current] = Workspace(folder: current) }
        self.history = history
        tidyHistory()
        frame = saved.value(.frame, or: frame)
        // `width` and `height` would hide a negative size.
        if !(frame.size.width > 0 && frame.size.height > 0) { frame = .zero }
        sidebarHidden = saved.value(.sidebarHidden, or: sidebarHidden)
        sidebarWidth = saved.value(.sidebarWidth, or: sidebarWidth).clamped(to: Self.sidebarWidths)
        panes = saved.list(.panes)
    }

    public func encode(to encoder: Encoder) throws {
        var saved = encoder.container(keyedBy: CodingKeys.self)
        try saved.encode(id, forKey: .id)
        try saved.encode(current, forKey: .current)
        // As a list: each workspace names its own folder.
        try saved.encode(foldersByUse.compactMap { workspaces[$0] }, forKey: .workspaces)
        try saved.encode(history, forKey: .history)
        try saved.encode(frame, forKey: .frame)
        try saved.encodeIfPresent(sidebarHidden, forKey: .sidebarHidden)
        try saved.encode(sidebarWidth, forKey: .sidebarWidth)
        if !panes.isEmpty { try saved.encode(panes, forKey: .panes) }
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var markdownOpensIn = ViewMode.preview
    public var otherOpensIn = ViewMode.contents
    public var autosave = false
    public var webMedia = true
    public var listing = ListingOptions()
    public var texOpensIn = ViewMode.side
    /// Whether Tectonic may download packages. Nil: not asked yet.
    public var tectonicMayDownload: Bool?

    public init() {}

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        markdownOpensIn = saved.value(.markdownOpensIn, or: markdownOpensIn)
        otherOpensIn = saved.value(.otherOpensIn, or: otherOpensIn)
        autosave = saved.value(.autosave, or: autosave)
        webMedia = saved.value(.webMedia, or: webMedia)
        listing = saved.value(.listing, or: listing)
        texOpensIn = saved.value(.texOpensIn, or: texOpensIn)
        tectonicMayDownload = saved.value(.tectonicMayDownload, or: tectonicMayDownload)
    }
}

/// Everything restored at launch. A file is open in one window at most, though in several of its folders.
public struct AppSession: Codable, Equatable, Sendable {
    /// Most recently used first.
    public internal(set) var windows: [WindowState] = []
    public private(set) var favorites: [FileID] = []
    /// What the owner called some of `favorites`.
    public private(set) var folderNames: [FileID: String] = [:]
    /// Folders, newest first.
    public private(set) var recents: [FileID] = []
    /// The tabs of folders whose windows were closed, newest first, one per folder.
    public private(set) var closed: [Workspace] = []
    public var preferences = Preferences()
    /// What the owner chose for a TeX project, by its main file.
    public var texProjects: [FileID: TeXSettings] = [:]
    /// The main file the owner chose, by the file it was asked for.
    public var texMains: [FileID: FileID] = [:]
    /// The share of the width that the text has beside the PDF, in every window.
    public var texDivider = AppSession.middle {
        didSet { texDivider = texDivider.clamped(to: 0.1...0.9) }
    }

    private static let middle = 0.5
    private static let recentLimit = 20, closedLimit = 100

    public init() {}

    // MARK: Windows and folders

    public mutating func newWindow(folder: URL) -> UUID {
        let folder = FileID(folder)
        windows.insert(WindowState(current: folder), at: 0)
        let id = windows[0].id
        show(folder, at: 0)
        return id
    }

    public mutating func switchFolder(_ window: UUID, to folder: URL) {
        guard let i = index(window) else { return }
        let folder = FileID(folder), previous = windows[i].current
        guard folder != previous else { return }
        show(folder, at: i)
        windows[i].history.append(previous)
        windows[i].tidyHistory()
    }

    public mutating func flipBack(_ window: UUID) {
        guard let i = index(window), let folder = windows[i].history.popLast() else { return }
        let previous = windows[i].current
        show(folder, at: i)
        windows[i].history.append(previous)
        windows[i].tidyHistory()
    }

    /// Brings the window to the front of `windows`.
    public mutating func use(_ window: UUID) {
        guard let i = index(window) else { return }
        windows.insert(windows.remove(at: i), at: 0)
    }

    public mutating func closeWindow(_ window: UUID) {
        guard let i = index(window) else { return }
        let closing = windows.remove(at: i)
        for i in windows.indices { windows[i].panes.removeAll { $0 == window } }
        for folder in closing.foldersByUse.reversed() {
            // One without tabs has nothing to restore, and must not replace an earlier one that has.
            guard let workspace = closing.workspaces[folder], !workspace.files.isEmpty else { continue }
            closed.removeAll { $0.folder == folder }
            closed.insert(workspace, at: 0)
        }
        closed = Array(closed.prefix(Self.closedLimit))
    }

    private mutating func show(_ folder: FileID, at i: Int) {
        if windows[i].workspaces[folder] == nil {
            windows[i].workspaces[folder] = reopen(folder, in: windows[i].id)
        }
        windows[i].current = folder
        recents.removeAll { $0 == folder }
        recents = Array(([folder] + recents).prefix(Self.recentLimit))
    }

    private mutating func reopen(_ folder: FileID, in window: UUID) -> Workspace {
        guard !windows.contains(where: { $0.workspaces[folder] != nil }),
              let i = closed.firstIndex(where: { $0.folder == folder })
        else { return Workspace(folder: folder) }
        var workspace = closed.remove(at: i)
        workspace.close(openFiles(outside: window))
        return workspace
    }

    // MARK: Finding

    /// Where a file is open, the shown folder of a window before its others.
    public func locate(_ file: FileID) -> (window: UUID, folder: FileID)? {
        for window in windows {
            for folder in window.foldersByUse where window.workspaces[folder]?.files.contains(file) == true {
                return (window.id, folder)
            }
        }
        return nil
    }

    /// The window showing the closest folder that contains the file.
    public func windowFor(_ file: FileID) -> UUID? {
        var best: (window: UUID, depth: Int)?
        for window in windows where file.isBelow(window.current) {
            let depth = window.current.path.split(separator: "/").count
            if best.map({ depth > $0.depth }) ?? true { best = (window.id, depth) }
        }
        return best?.window
    }

    public func openFiles(in window: UUID) -> Set<FileID> {
        index(window).map { windows[$0].files } ?? []
    }

    private var openFiles: Set<FileID> {
        windows.reduce(into: []) { $0.formUnion($1.files) }
    }

    private func openFiles(outside window: UUID) -> Set<FileID> {
        windows.filter { $0.id != window }.reduce(into: []) { $0.formUnion($1.files) }
    }

    private func index(_ window: UUID) -> Int? { windows.firstIndex { $0.id == window } }

    // MARK: Changing a window

    /// Changes the tabs of one of the window's folders, the shown one unless another is named. A change that
    /// would open a file that is open in another window is refused as a whole, and false is returned: to move
    /// a tab, close it there first.
    @discardableResult
    public mutating func changeStrip(_ window: UUID, folder: FileID? = nil,
                                     _ change: (inout TabStrip) -> Void) -> Bool {
        let elsewhere = openFiles(outside: window)
        var isChanged = false
        edit(window, folder) {
            var strip = $0.strip
            change(&strip)
            guard elsewhere.isDisjoint(with: strip.items.flatMap(\.files)) else { return }
            $0.strip = strip
            $0.pruneViews()
            isChanged = true
        }
        return isChanged
    }

    public mutating func setView(_ view: ViewState, for file: FileID, in window: UUID, folder: FileID? = nil) {
        var view = view
        // JSON has no way to write these, and saving would fail.
        if !view.topOffset.isFinite { view.topOffset = 0 }
        edit(window, folder) {
            if $0.files.contains(file) { $0.views[file] = view }
        }
    }

    public mutating func setExpanded(_ folder: FileID, _ isExpanded: Bool, in window: UUID) {
        edit(window, nil) {
            if isExpanded { $0.expanded.insert(folder.path) } else { $0.expanded.remove(folder.path) }
        }
    }

    public mutating func setLayout(_ window: UUID, frame: CGRect, sidebarHidden: Bool?, sidebarWidth: Double) {
        guard let i = index(window) else { return }
        if [frame.origin.x, frame.origin.y, frame.width, frame.height].allSatisfy(\.isFinite) {
            windows[i].frame = frame
        }
        windows[i].sidebarHidden = sidebarHidden
        guard sidebarWidth.isFinite else { return }
        let width = sidebarWidth.clamped(to: WindowState.sidebarWidths)
        guard width != windows[i].shownSidebarWidth else { return }
        windows[i].sidebarWidth = width
        windows[i].workspaces[windows[i].current]?.sidebarWidth = width
    }

    /// Says which windows are the panes to the right of this one.
    public mutating func setPanes(_ window: UUID, _ panes: [UUID]) {
        guard let i = index(window) else { return }
        windows[i].panes = panes
        tidyPanes()
    }

    /// Every window is a pane once at most, and none that has panes is one itself.
    private mutating func tidyPanes() {
        let all = Set(windows.map(\.id)), firsts = Set(windows.filter { !$0.panes.isEmpty }.map(\.id))
        var seen: Set<UUID> = []
        for i in windows.indices {
            windows[i].panes = windows[i].panes.filter { all.contains($0) && !firsts.contains($0) && seen.insert($0).inserted }
        }
    }

    public mutating func setFavorite(_ folder: URL, _ isFavorite: Bool) {
        let folder = FileID(folder)
        if !isFavorite {
            favorites.removeAll { $0 == folder }
            folderNames[folder] = nil
        } else if !favorites.contains(folder) {
            favorites.append(folder)
        }
    }

    /// Of saved folders only. Spaces around it don't count; nil or nothing takes the name away.
    public mutating func setFolderName(_ folder: FileID, _ name: String?) {
        guard favorites.contains(folder) else { return }
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        folderNames[folder] = name.isEmpty ? nil : name
    }

    /// The same place in the list and the same name, for a folder that was found somewhere else.
    public mutating func replaceFavorite(_ old: FileID, with new: FileID) {
        guard old != new, let i = favorites.firstIndex(of: old) else { return }
        favorites[i] = new
        favorites = favorites.enumerated().filter { $0.offset == i || $0.element != new }.map(\.element)
        if let name = folderNames.removeValue(forKey: old) { folderNames[new] = name }
    }

    /// Takes a folder out of both lists, say because it is gone from the disk. Its tabs are not touched.
    public mutating func forget(_ folder: FileID) {
        favorites.removeAll { $0 == folder }
        folderNames[folder] = nil
        recents.removeAll { $0 == folder }
    }

    private mutating func edit(_ window: UUID, _ folder: FileID?, _ change: (inout Workspace) -> Void) {
        guard let i = index(window) else { return }
        let folder = folder ?? windows[i].current
        guard var workspace = windows[i].workspaces[folder] else { return }
        change(&workspace)
        windows[i].workspaces[folder] = workspace
    }

    // MARK: Renaming

    /// Follows a file or folder that was renamed or moved. Take `old` before the move: afterwards the disk can
    /// no longer tell how it was spelled. Two folders that become one are joined.
    /// Returns the files that were open in a window and lost their tabs, among them one whose name a renamed
    /// file took over: whatever is unsaved for them has no tab any more.
    @discardableResult
    public mutating func rename(_ old: FileID, to new: FileID) -> Set<FileID> {
        guard old != new else { return [] }
        func moved(_ id: FileID) -> FileID { id.following(old, to: new) }
        func isSource(_ id: FileID) -> Bool { id == old || id.isBelow(old) }

        // A tab already under a name that an open file is about to take is of a file gone from the disk.
        let before = openFiles
        let taken = Set(before.filter(isSource).map(moved))
        for i in windows.indices {
            // Within one window the strip merges the two tabs itself.
            let stale = taken.subtracting(windows[i].files.filter(isSource).map(moved))
            for folder in windows[i].workspaces.keys { windows[i].workspaces[folder]?.close(stale) }
        }

        for i in windows.indices {
            // The one on screen leads a joining, else the moved one.
            func rank(_ folder: FileID) -> Int { folder == windows[i].current ? 0 : isSource(folder) ? 1 : 2 }
            var workspaces: [FileID: Workspace] = [:], arrived: [FileID: Set<FileID>] = [:]
            for folder in windows[i].workspaces.keys.sorted(by: { (rank($0), $0.path) < (rank($1), $1.path) }) {
                var workspace = windows[i].workspaces[folder]!
                let moved = workspace.rename(old, to: new)
                if workspaces[workspace.folder] == nil {
                    workspaces[workspace.folder] = workspace
                    arrived[workspace.folder] = moved
                } else {
                    let theirs = moved.subtracting(arrived[workspace.folder] ?? [])
                    workspaces[workspace.folder]?.join(workspace, movedThere: theirs)
                }
            }
            windows[i].workspaces = workspaces
            windows[i].current = moved(windows[i].current)
            windows[i].history = windows[i].history.map(moved)
            windows[i].tidyHistory()
        }

        renameClosed(old, to: new)
        // Where two saved folders become one, the name of the first in the list wins.
        var names: [FileID: String] = [:]
        for folder in favorites where names[moved(folder)] == nil { names[moved(folder)] = folderNames[folder] }
        folderNames = names
        favorites = unique(favorites.map(moved))
        recents = unique(recents.map(moved))
        let byPath = { (a: FileID, b: FileID) in a.path < b.path }
        texProjects = Dictionary(texProjects.keys.sorted(by: byPath).map { (moved($0), texProjects[$0]!) }) { first, _ in first }
        texMains = Dictionary(texMains.keys.sorted(by: byPath).map { (moved($0), moved(texMains[$0]!)) }) { first, _ in first }
        let after = openFiles
        return before.filter { !isSource($0) && (taken.contains($0) || !after.contains($0)) }
    }

    private mutating func renameClosed(_ old: FileID, to new: FileID) {
        var joined: [Workspace] = [], arrived: [FileID: Set<FileID>] = [:]
        for var workspace in closed {
            let isMoved = workspace.folder == old || workspace.folder.isBelow(old)
            let moved = workspace.rename(old, to: new), before = arrived[workspace.folder] ?? []
            arrived[workspace.folder] = before.union(moved)
            guard let i = joined.firstIndex(where: { $0.folder == workspace.folder }) else {
                joined.append(workspace)
                continue
            }
            // In the newer one's place, led by the moved one.
            if isMoved {
                workspace.join(joined[i], movedThere: before.subtracting(moved))
                joined[i] = workspace
            } else {
                joined[i].join(workspace, movedThere: moved.subtracting(before))
            }
        }
        closed = joined
    }

    // MARK: Saving

    private enum CodingKeys: String, CodingKey {
        case windows, favorites, folderNames, recents, closed, preferences, texProjects, texMains, texDivider
    }

    /// The folder as plain text.
    private struct FolderName: Codable {
        let folder: FileID
        let name: String

        private enum CodingKeys: String, CodingKey { case folder, name }

        init(folder: FileID, name: String) {
            self.folder = folder
            self.name = name
        }

        init(from decoder: Decoder) throws {
            let saved = try decoder.container(keyedBy: CodingKeys.self)
            guard let folder = FileID(saved: try saved.decode(String.self, forKey: .folder)) else {
                throw DecodingError.dataCorruptedError(forKey: .folder, in: saved, debugDescription: "Not a full path")
            }
            self.init(folder: folder, name: try saved.decode(String.self, forKey: .name))
        }

        func encode(to encoder: Encoder) throws {
            var saved = encoder.container(keyedBy: CodingKeys.self)
            try saved.encode(folder.path, forKey: .folder)
            try saved.encode(name, forKey: .name)
        }
    }

    /// Both files as plain text.
    private struct TeXProjectEntry: Codable {
        let main: String
        let settings: TeXSettings
    }

    private struct TeXMainEntry: Codable {
        let file, main: String
    }

    /// Takes what it can from a saved session and repairs what breaks the rules above.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        var ids: Set<UUID> = [], open: Set<FileID> = []
        for var window in saved.list(.windows) as [WindowState] {
            if !ids.insert(window.id).inserted { window.id = UUID() }
            for folder in window.workspaces.keys { window.workspaces[folder]?.close(open) }
            open.formUnion(window.files)
            windows.append(window)
        }
        tidyPanes()
        favorites = unique(saved.list(.favorites))
        for entry in saved.list(.folderNames) as [FolderName] where folderNames[entry.folder] == nil {
            setFolderName(entry.folder, entry.name)
        }
        recents = Array(unique(saved.list(.recents)).prefix(Self.recentLimit))
        var folders: Set<FileID> = []
        closed = Array((saved.list(.closed) as [Workspace])
            .filter { !$0.files.isEmpty && folders.insert($0.folder).inserted }.prefix(Self.closedLimit))
        preferences = saved.value(.preferences, or: preferences)
        texDivider = saved.value(.texDivider, or: texDivider).clamped(to: 0.1...0.9)
        // A path that `FileID` could not have made is as lost as an entry that cannot be read.
        for entry in saved.list(.texProjects) as [TeXProjectEntry] {
            if let main = FileID(saved: entry.main) { texProjects[main] = entry.settings }
        }
        for entry in saved.list(.texMains) as [TeXMainEntry] {
            if let file = FileID(saved: entry.file), let main = FileID(saved: entry.main) { texMains[file] = main }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var saved = encoder.container(keyedBy: CodingKeys.self)
        try saved.encode(windows, forKey: .windows)
        try saved.encode(favorites, forKey: .favorites)
        // Sorted, so that the same session is always saved as the same bytes.
        let names = folderNames.sorted { $0.key.path < $1.key.path }.map { FolderName(folder: $0.key, name: $0.value) }
        if !names.isEmpty { try saved.encode(names, forKey: .folderNames) }
        try saved.encode(recents, forKey: .recents)
        try saved.encode(closed, forKey: .closed)
        try saved.encode(preferences, forKey: .preferences)
        let projects = texProjects.sorted { $0.key.path < $1.key.path }
            .map { TeXProjectEntry(main: $0.key.path, settings: $0.value) }
        if !projects.isEmpty { try saved.encode(projects, forKey: .texProjects) }
        let mains = texMains.sorted { $0.key.path < $1.key.path }
            .map { TeXMainEntry(file: $0.key.path, main: $0.value.path) }
        if !mains.isEmpty { try saved.encode(mains, forKey: .texMains) }
        if texDivider != Self.middle { try saved.encode(texDivider, forKey: .texDivider) }
    }

    private func unique(_ folders: [FileID]) -> [FileID] {
        var seen: Set<FileID> = []
        return folders.filter { seen.insert($0).inserted }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
