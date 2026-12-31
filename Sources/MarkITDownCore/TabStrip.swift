import Foundation

/// One tab: a single file, or a pile of several.
public struct TabItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public fileprivate(set) var files: [FileID]
    /// The file the tab shows.
    public fileprivate(set) var front: FileID
    /// Replaced by the next temporary open. Never a pile and never pinned.
    public fileprivate(set) var isTemporary = false
    public fileprivate(set) var isPinned = false
    public fileprivate(set) var pileName: String?

    public var isPile: Bool { files.count > 1 }

    fileprivate init(_ file: FileID, id: UUID = UUID()) {
        self.id = id
        files = [file]
        front = file
    }

    /// Only a tab without files cannot be repaired. `TabStrip` settles what involves other tabs.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        files = saved.list(.files)
        guard let first = files.first else {
            throw DecodingError.dataCorruptedError(forKey: .files, in: saved, debugDescription: "A tab without files")
        }
        id = saved.value(.id, or: UUID())
        front = saved.value(.front, or: first)
        isTemporary = saved.value(.isTemporary, or: false)
        isPinned = saved.value(.isPinned, or: false)
        pileName = saved.value(.pileName, or: nil)
    }

    fileprivate func withNewID() -> TabItem {
        var copy = TabItem(front)
        copy.files = files
        copy.isTemporary = isTemporary
        copy.isPinned = isPinned
        copy.pileName = pileName
        return copy
    }
}

/// Where on a tab something is dropped: the middle piles, the edges reorder.
public enum DropZone: Sendable {
    case before, onto, after

    /// `fraction` is how far across the tab the pointer is, from 0 to 1.
    public static func at(_ fraction: Double) -> DropZone {
        fraction < 0.25 ? .before : fraction > 0.75 ? .after : .onto
    }
}

/// The tabs of one folder in one window. A file is in at most one of them, and pinned tabs come first.
/// A call that names an unknown tab or a file that is not open changes nothing.
public struct TabStrip: Codable, Equatable, Sendable {
    public private(set) var items: [TabItem] = []
    public private(set) var active: UUID?
    /// The open files, most recently used first.
    public private(set) var recent: [FileID] = []

    public init() {}

    /// Repairs what breaks the rules above, so that a damaged session costs no tabs.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        items = saved.list(.items)
        recent = saved.list(.recent)
        active = saved.value(.active, or: nil)
        repair()
    }

    private mutating func repair() {
        var files: Set<FileID> = [], ids: Set<UUID> = [], hasTemporary = false
        let held = items
        items = []
        for var item in held {
            item.files = item.files.filter { files.insert($0).inserted }
            guard let first = item.files.first else { continue }
            if !item.files.contains(item.front) { item.front = first }
            if !ids.insert(item.id).inserted { item = item.withNewID() }
            if item.isPile || item.isPinned || hasTemporary { item.isTemporary = false }
            if !item.isPile || item.pileName?.isEmpty == true { item.pileName = nil }
            hasTemporary = hasTemporary || item.isTemporary
            items.append(item)
        }
        items = items.filter(\.isPinned) + items.filter { !$0.isPinned }

        var used: Set<FileID> = []
        recent = recent.filter { files.contains($0) && used.insert($0).inserted }
        recent += items.flatMap(\.files).filter { !used.contains($0) }
        if index(ofItem: active) == nil {
            active = recent.first.flatMap { index(of: $0) }.map { items[$0].id }
        }
        settle()
    }

    public var activeFile: FileID? { items.first { $0.id == active }?.front }

    /// Takes over another strip's tabs, after its own. A tab of its own stays where it is, and is permanent
    /// or pinned if the file's tab was so in either strip.
    mutating func join(_ other: TabStrip) {
        for theirs in other.items {
            for i in items.indices where items[i].files.contains(where: theirs.files.contains) {
                if !theirs.isTemporary { items[i].isTemporary = false }
                if theirs.isPinned { items[i].isPinned = true }
            }
        }
        items += other.items
        recent += other.recent
        active = active ?? other.active
        repair()
    }

    // MARK: Opening and selecting

    public mutating func open(_ file: FileID, permanent: Bool) {
        defer { settle() }
        if let i = index(of: file) {
            select(file: file)
            if permanent { items[i].isTemporary = false }
            return
        }
        var item = TabItem(file)
        item.isTemporary = !permanent
        if !permanent, let i = items.firstIndex(where: \.isTemporary) {
            items[i] = item
        } else {
            let right = index(ofItem: active).map { $0 + 1 } ?? items.count
            items.insert(item, at: max(right, pinnedCount))
        }
        active = item.id
    }

    public mutating func select(_ item: UUID) {
        guard index(ofItem: item) != nil else { return }
        active = item
        settle()
    }

    public mutating func select(file: FileID) {
        guard let i = index(of: file) else { return }
        items[i].front = file
        select(items[i].id)
    }

    // MARK: Closing

    public mutating func close(file: FileID) {
        take(file)
        settle()
    }

    public mutating func close(item: UUID) {
        guard let i = index(ofItem: item) else { return }
        remove(at: i)
        settle()
    }

    public mutating func closeOthers(than item: UUID) {
        guard index(ofItem: item) != nil else { return }
        items.removeAll { $0.id != item && !$0.isPinned }
        if index(ofItem: active) == nil { active = item }
        settle()
    }

    public mutating func closeAll() {
        for i in items.indices.reversed() where !items[i].isPinned { remove(at: i) }
        settle()
    }

    // MARK: Arranging

    public mutating func makePermanent(_ file: FileID) {
        guard let i = index(of: file) else { return }
        items[i].isTemporary = false
    }

    public mutating func setPinned(_ item: UUID, _ pinned: Bool) {
        guard let i = index(ofItem: item), items[i].isPinned != pinned else { return }
        var moved = items.remove(at: i)
        moved.isPinned = pinned
        if pinned { moved.isTemporary = false }
        // The border between the two groups: the last of the pinned, or the first of the others.
        items.insert(moved, at: pinnedCount)
    }

    /// Nil `before` means the end. The tab stays within its group, pinned or not.
    public mutating func move(item: UUID, before: UUID?) {
        guard item != before, let from = index(ofItem: item),
              before == nil || index(ofItem: before) != nil
        else { return }
        let moved = items.remove(at: from)
        let to = index(ofItem: before) ?? items.count
        items.insert(moved, at: moved.isPinned ? min(to, pinnedCount) : max(to, pinnedCount))
    }

    // MARK: Piles

    public mutating func pile(item: UUID, onto: UUID) {
        guard item != onto, let from = index(ofItem: item), index(ofItem: onto) != nil else { return }
        let dropped = items.remove(at: from)
        join(dropped.files, onto: onto, front: dropped.front, name: dropped.pileName)
    }

    public mutating func pile(file: FileID, onto: UUID) {
        guard let target = index(ofItem: onto), !items[target].files.contains(file) else { return }
        take(file)
        join([file], onto: onto, front: file)
    }

    /// Makes the file a tab of its own in front of `before`, or at the end.
    public mutating func pull(file: FileID, before: UUID?) {
        guard let i = index(of: file), before == nil || index(ofItem: before) != nil else { return }
        guard items[i].isPile else { return move(item: items[i].id, before: before) }
        take(file)
        let item = TabItem(file)
        items.insert(item, at: max(index(ofItem: before) ?? items.count, pinnedCount))
        active = item.id
        settle()
    }

    public mutating func unpile(_ item: UUID) {
        guard let i = index(ofItem: item), items[i].isPile else { return }
        let pile = items[i]
        // The front file keeps the pile's id, so an active pile leaves that file active.
        items.replaceSubrange(i...i, with: pile.files.map { file in
            var single = TabItem(file, id: file == pile.front ? pile.id : UUID())
            single.isPinned = pile.isPinned
            return single
        })
        settle()
    }

    /// Nil or empty takes the name away. Only a pile has one.
    public mutating func name(_ item: UUID, _ name: String?) {
        guard let i = index(ofItem: item), items[i].isPile else { return }
        items[i].pileName = name?.isEmpty == true ? nil : name
    }

    /// Gathers the lone, unpinned tabs from this file's folder into the file's tab.
    public mutating func pileFolder(of file: FileID) {
        guard let i = index(of: file) else { return }
        let target = items[i].id
        let folder = file.url.deletingLastPathComponent().path
        let gathered = items.filter {
            $0.id != target && !$0.isPile && !$0.isPinned && $0.front.url.deletingLastPathComponent().path == folder
        }
        guard !gathered.isEmpty else { return }
        // Whatever is on screen stays there.
        let shown = gathered.first { $0.id == active }?.front
        let ids = Set(gathered.map(\.id))
        items.removeAll { ids.contains($0.id) }
        let t = index(ofItem: target)!
        items[t].files += gathered.map(\.front)
        items[t].isTemporary = false
        if let shown {
            items[t].front = shown
            active = target
        }
        settle()
    }

    // MARK: Renaming and labels

    /// Follows one renamed file. For a renamed folder, call this once for each file in it.
    public mutating func rename(_ file: FileID, to new: FileID) {
        guard index(of: file) != nil else { return }
        var replacedActive = false
        // Within one pile, a replaced file that was in front leaves the merged one there.
        let wasFront = items.contains { $0.front == new && $0.files.contains(file) }
        // Equal values can still spell the name differently, so only a different file is closed.
        if new != file {
            replacedActive = activeFile == new
            take(new)
            recent.removeAll { $0 == new }
        }
        let i = index(of: file)!
        items[i].files = items[i].files.map { $0 == file ? new : $0 }
        if wasFront || items[i].front == file { items[i].front = new }
        recent = recent.map { $0 == file ? new : $0 }
        if replacedActive { select(file: new) }
        settle()
    }

    /// The file's name, with as much of its folder as it takes to tell it from open files of the same name.
    public func label(for file: FileID) -> (name: String, folder: String?) {
        let name = file.url.lastPathComponent
        let others = recent.filter { $0 != file && $0.url.lastPathComponent == name }.map(Self.folders)
        guard !others.isEmpty else { return (name, nil) }
        let own = Self.folders(file)
        var depth = 1
        while depth < own.count, others.contains(where: { $0.suffix(depth) == own.suffix(depth) }) { depth += 1 }
        let folder = own.suffix(depth).joined(separator: "/")
        return (name, folder.isEmpty ? "/" : folder)
    }

    // MARK: Shared steps

    private var pinnedCount: Int { items.count(where: \.isPinned) }

    private func index(ofItem id: UUID?) -> Int? { items.firstIndex { $0.id == id } }

    private func index(of file: FileID) -> Int? { items.firstIndex { $0.files.contains(file) } }

    private static func folders(_ file: FileID) -> [Substring] { Array(file.path.split(separator: "/").dropLast()) }

    private mutating func join(_ files: [FileID], onto: UUID, front: FileID, name: String? = nil) {
        let t = index(ofItem: onto)!
        items[t].files += files
        items[t].front = front
        items[t].isTemporary = false
        items[t].pileName = items[t].pileName ?? name
        active = onto
        settle()
    }

    /// Takes one file out of its tab. A tab left empty goes; a pile left with one file is a normal tab.
    private mutating func take(_ file: FileID) {
        guard let i = index(of: file) else { return }
        guard items[i].isPile else { return remove(at: i) }
        items[i].files.removeAll { $0 == file }
        if items[i].front == file {
            items[i].front = recent.first(where: items[i].files.contains) ?? items[i].files[0]
        }
        if !items[i].isPile { items[i].pileName = nil }
    }

    /// If the active tab goes, its right neighbour takes over, else its left one.
    private mutating func remove(at i: Int) {
        let removed = items.remove(at: i)
        guard removed.id == active else { return }
        active = items.isEmpty ? nil : items[min(i, items.count - 1)].id
    }

    /// Drops closed files from `recent` and puts the one on screen first.
    private mutating func settle() {
        let open = Set(items.flatMap(\.files))
        let shown = activeFile
        recent.removeAll { !open.contains($0) || $0 == shown }
        if let activeFile = shown { recent.insert(activeFile, at: 0) }
    }
}
