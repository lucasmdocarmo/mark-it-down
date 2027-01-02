import Foundation

public enum FileOperationError: Error, Equatable, LocalizedError {
    case invalidName(String)
    case exists(String)
    case intoItself
    case locked(String)
    case changed(String)
    case notRemovable(String)
    case bothExist(String)
    case partlyRemoved(String)
    case incompleteDuplicate(String)
    case failed(String)

    static func system(_ code: Int32) -> Self { .failed(String(cString: strerror(code))) }

    public var errorDescription: String? {
        switch self {
        case .invalidName(let name): "“\(name)” can’t be used as a name."
        case .exists(let name): "An item named “\(name)” already exists here."
        case .intoItself: "A folder can’t be moved into itself."
        case .locked(let name): "“\(name)” is locked."
        case .notRemovable(let name): "You don’t have permission to move “\(name)” from where it is."
        case .changed(let name): "“\(name)” changed while it was being moved, so it was left where it was."
        case .bothExist(let name):
            "“\(name)” was copied, but the original was not removed. Both exist and may differ, so compare them "
                + "before you delete either."
        case .partlyRemoved(let name):
            "“\(name)” was copied in full, but only part of the original could be removed. Keep the copy."
        case .incompleteDuplicate(let name): "“\(name)” was made, but without its lock or all of its access rules."
        case .failed(let reason): reason
        }
    }
}

/// What the tree's menu does to files. Nothing here replaces or permanently deletes an existing item.
public enum FileOperations {
    public static func newFile(in folder: URL) throws -> URL {
        try numbered(in: folder, isFolder: false, name: { $0 == 1 ? "Untitled.md" : "Untitled \($0).md" }) {
            let file = open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
            guard file >= 0 else { return errno }
            close(file)
            return 0
        }
    }

    /// An empty file with exactly this name, extension included.
    public static func newFile(in folder: URL, named name: String) throws -> URL {
        try validate(name)
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        let file = open(folder.path + "/" + name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard file >= 0 else { throw errno == EEXIST ? FileOperationError.exists(name) : .system(errno) }
        close(file)
        return url
    }

    public static func newFolder(in folder: URL) throws -> URL {
        try numbered(in: folder, isFolder: true, name: { $0 == 1 ? "New Folder" : "New Folder \($0)" }) {
            mkdir($0, 0o777) == 0 ? 0 : errno
        }
    }

    /// A folder `name` in `folder` with a copy of all that is in `template`, and its `main.tex` as the result. Nothing
    /// that is there is written over, also not what appears while this runs: each step fails if its place is taken.
    public static func newProject(in folder: URL, named name: String, from template: URL) throws -> URL {
        try validate(name)
        // Read first, so that a template that is missing leaves nothing behind. Parents come before what is in them.
        let parts = try FileManager.default.subpathsOfDirectory(atPath: template.path).sorted()
            .filter { !$0.split(separator: "/").contains { $0.hasPrefix(".") } }
            .map { part -> (path: String, content: Data?) in
                let url = template.appending(path: part)
                var isFolder: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
                return (part, isFolder.boolValue ? nil : try Data(contentsOf: url))
            }
        let project = folder.appending(path: name, directoryHint: .isDirectory)
        guard mkdir(folder.path + "/" + name, 0o777) == 0 else {
            throw errno == EEXIST ? FileOperationError.exists(name) : .system(errno)
        }
        // What is made by now stays: nothing is removed to tidy up.
        do {
            for (path, content) in parts {
                let url = project.appending(path: path)
                if let content {
                    try content.write(to: url, options: .withoutOverwriting)
                } else if mkdir(url.path, 0o777) != 0 {
                    throw FileOperationError.system(errno)
                }
            }
        } catch {
            throw FileOperationError.failed("The folder “\(name)” was made, but not all of it: \(error.localizedDescription)")
        }
        return project.appending(path: "main.tex", directoryHint: .notDirectory)
    }

    public static func rename(_ url: URL, to name: String) throws -> URL {
        try rename(url, to: name, using: systemRename)
    }

    public static func duplicate(_ url: URL) throws -> URL {
        try duplicate(url, setting: systemSetFlags)
    }

    /// How a step reaches an item. A path means the link itself, not what it points to. A descriptor stays with its
    /// item when another program gives the name to something else.
    enum Target {
        case path(String), descriptor(Int32)
    }

    /// Sets an item's flags and returns 0 or the error number.
    typealias SetFlags = @Sendable (Target, UInt32) -> Int32

    static let systemSetFlags: SetFlags = { item, flags in
        let result = switch item {
        case .path(let path): lchflags(path, flags)
        case .descriptor(let file): fchflags(file, flags)
        }
        return result == 0 ? 0 : errno
    }

    /// How access lists are written; tests stand in for a drive that has none.
    struct AccessLists: Sendable {
        /// Returns 0 or the error number.
        var set: @Sendable (Target, acl_t) -> Int32 = { item, list in
            switch item {
            case .path(let path):
                guard isLink(path) else { return acl_set_link_np(path, ACL_TYPE_EXTENDED, list) == 0 ? 0 : errno }
                // The call for paths refuses every link, as if the drive had no lists.
                let link = open(path, O_RDONLY | O_SYMLINK | O_CLOEXEC)
                guard link >= 0 else { return errno }
                defer { close(link) }
                return acl_set_fd(link, list) == 0 ? 0 : errno
            case .descriptor(let file): return acl_set_fd(file, list) == 0 ? 0 : errno
            }
        }
        /// What the system says about an item's drive: 0 when it has no lists.
        var support: @Sendable (Target) -> Int = { item in
            switch item {
            // The folder, since `pathconf` would follow a link.
            case .path(let path): pathconf((path as NSString).deletingLastPathComponent, _PC_EXTENDED_SECURITY_NP)
            case .descriptor(let file): fpathconf(file, _PC_EXTENDED_SECURITY_NP)
            }
        }
        /// Who may rename and remove a copy that is not finished.
        var user = geteuid()
    }

    static func duplicate(
        _ url: URL, setting setFlags: SetFlags = systemSetFlags, lists: AccessLists = AccessLists()
    ) throws -> URL {
        let name = url.lastPathComponent as NSString
        let folder = url.deletingLastPathComponent()
        let entry = FolderLister.Entry(name: name as String, info: status(url.path), isLink: false)
        // A dot in a folder's name starts no extension.
        let ext = entry.isFolder(at: url.path) ? "" : name.pathExtension
        let stem = ext.isEmpty ? name as String : name.deletingPathExtension
        // Copied under another name first, so that a copy that fails leaves nothing half made.
        let made = try withCopy(of: url.path, in: folder.path, setting: setFlags, lists: lists) { copy in
            var number = 1
            while true {
                let candidate = stem + (number == 1 ? " copy" : " copy \(number)") + (ext.isEmpty ? "" : "." + ext)
                try validate(candidate)
                do {
                    try renameExclusive(copy, folder.path + "/" + candidate, using: systemRename)
                    return folder.path + "/" + candidate
                } catch FileOperationError.exists {
                    number += 1
                }
            }
        }
        guard made.isComplete else {
            throw FileOperationError.incompleteDuplicate((made.path as NSString).lastPathComponent)
        }
        return item(made.path)
    }

    public static func move(_ url: URL, into folder: URL) throws -> URL {
        try move(url, into: folder, using: systemRename)
    }

    /// `trashing` moves the item and says where to; tests pass their own.
    public static func trash(_ url: URL, using trashing: (URL) throws -> URL = systemTrash) throws -> URL {
        // Without the slash that a folder's URL ends in: after a link it means the folder linked to.
        try trashing(URL(filePath: url.path, directoryHint: .notDirectory))
    }

    public static func systemTrash(_ url: URL) throws -> URL {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL? ?? url
    }

    // MARK: - Renaming

    /// Renames only if nothing has the new name, and returns 0 or the error number.
    typealias ExclusiveRename = @Sendable (String, String) -> Int32

    static let systemRename: ExclusiveRename = { from, to in
        renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    static func rename(_ url: URL, to name: String, using exclusive: ExclusiveRename) throws -> URL {
        try validate(name)
        // By bytes: two spellings of an accent are equal strings but different names.
        if url.lastPathComponent.utf8.elementsEqual(name.utf8) { return url }
        let destination = url.deletingLastPathComponent().path + "/" + name
        try renameExclusive(url.path, destination, using: exclusive)
        return item(destination)
    }

    static func move(
        _ url: URL, into folder: URL, using exclusive: ExclusiveRename, lists: AccessLists = AccessLists()
    ) throws -> URL {
        let source = url.path
        let destination = folder.path + "/" + url.lastPathComponent
        guard let original = status(source) else { throw FileOperationError.system(errno) }
        var parent = stat(), target = stat()
        guard stat(url.deletingLastPathComponent().path, &parent) == 0, stat(folder.path, &target) == 0
        else { throw FileOperationError.system(errno) }
        if same(parent, target) { return url }
        if original.st_mode & S_IFMT == S_IFDIR, try isInside(folder.path, original) {
            throw FileOperationError.intoItself
        }
        do {
            try renameExclusive(source, destination, using: exclusive)
        } catch let error where error as? FileOperationError == .system(EXDEV) {
            guard status(destination) == nil else { throw FileOperationError.exists(url.lastPathComponent) }
            // The original could not be removed afterwards.
            if let locked = tree(source).first(where: { (status($0)?.st_flags ?? 0) & lockFlags != 0 }) {
                throw FileOperationError.locked((locked as NSString).lastPathComponent)
            }
            if let kept = tree(source).first(where: { !mayRemove($0) }) {
                throw FileOperationError.notRemovable((kept as NSString).lastPathComponent)
            }
            let files = FileManager.default
            let made = try withCopy(of: source, in: folder.path, setting: systemSetFlags, lists: lists) { copy in
                // Something may have been saved into the source while it was being copied.
                guard files.contentsEqual(atPath: source, andPath: copy) else {
                    throw FileOperationError.changed(url.lastPathComponent)
                }
                try renameExclusive(copy, destination, using: exclusive)
                return destination
            }
            // From here on nothing at the destination is touched. The source goes last, and only if what is at the
            // destination now, whoever put it there, still holds all that the source does.
            // Listed before the comparison, which fails if anything is added later.
            let items = tree(source)
            guard made.isComplete, files.contentsEqual(atPath: source, andPath: destination)
            else { throw FileOperationError.bothExist(url.lastPathComponent) }
            do {
                try files.removeItem(atPath: source)
            } catch {
                // A folder's removal can stop part way.
                let isWhole = items.allSatisfy { status($0) != nil }
                throw isWhole ? FileOperationError.bothExist(url.lastPathComponent)
                    : .partlyRemoved(url.lastPathComponent)
            }
        }
        return item(destination)
    }

    private static func renameExclusive(_ from: String, _ to: String, using exclusive: ExclusiveRename) throws {
        let code = exclusive(from, to)
        if code == 0 { return }
        let unsupported = code == ENOTSUP || code == EINVAL
        guard code == EEXIST || unsupported else { throw FileOperationError.system(code) }
        let free = unsupported && status(to) == nil
        guard free || isSameEntry(from, to) else {
            throw FileOperationError.exists((to as NSString).lastPathComponent)
        }
        guard Darwin.rename(from, to) == 0 else { throw FileOperationError.system(errno) }
    }

    /// A disk that ignores case finds the item itself under its new name.
    private static func isSameEntry(_ from: String, _ to: String) -> Bool {
        let folder = (from as NSString).deletingLastPathComponent
        let name = (to as NSString).lastPathComponent
        guard folder == (to as NSString).deletingLastPathComponent,
              let old = status(from), let new = status(to), same(old, new),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder)
        else { return false }
        // An entry spelled exactly so is another one, a hard link.
        return !names.contains { $0.utf8.elementsEqual(name.utf8) }
    }

    // MARK: - Helpers

    private static func validate(_ name: String) throws {
        // By bytes: a "/" followed by an accent is one character that is not "/".
        if name.allSatisfy(\.isWhitespace) || name == "." || name == ".."
            || name.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ":") || $0 == 0 })
            || name.utf8.count > 255 {
            throw FileOperationError.invalidName(name)
        }
    }

    private static func numbered(
        in folder: URL, isFolder: Bool, name: (Int) -> String, create: (String) -> Int32
    ) throws -> URL {
        var number = 1
        while true {
            let candidate = name(number)
            let code = create(folder.path + "/" + candidate)
            if code == 0 {
                return folder.appending(path: candidate, directoryHint: isFolder ? .isDirectory : .notDirectory)
            }
            guard code == EEXIST else { throw FileOperationError.system(code) }
            number += 1
        }
    }

    /// Flags that keep an item from being renamed or removed.
    private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND)

    /// The item and everything in it, links not followed.
    private static func tree(_ path: String) -> [String] {
        // The enumerator would follow a link that it starts at.
        guard let info = status(path), info.st_mode & S_IFMT == S_IFDIR else { return [path] }
        let below = FileManager.default.enumerator(atPath: path)?.allObjects as? [String] ?? []
        return [path] + below.map { path + "/" + $0 }
    }

    /// Asks the system, which weighs locks, permissions and access rules. A drive that cannot say is not refused.
    private static func mayRemove(_ path: String) -> Bool {
        faccessat(AT_FDCWD, path, _DELETE_OK, AT_SYMLINK_NOFOLLOW) == 0 || ![EACCES, EPERM, EROFS].contains(errno)
    }

    /// The access rules of an item. Nil when it has none. The caller frees them.
    private static func accessList(of item: Target) -> acl_t? {
        switch item {
        case .path(let path): acl_get_link_np(path, ACL_TYPE_EXTENDED)
        case .descriptor(let file): acl_get_fd_np(file, ACL_TYPE_EXTENDED)
        }
    }

    /// As `accessList`, but rules that cannot be read are an error.
    private static func readAccessList(of item: Target, using lists: AccessLists) throws -> acl_t? {
        if let list = accessList(of: item) { return list }
        try check(errno == ENOENT ? 0 : errno, at: item, using: lists)
        return nil
    }

    /// A drive without access lists has nothing to read or write, which is no failure.
    private static func check(_ code: Int32, at item: Target, using lists: AccessLists) throws {
        guard code == 0 || DocumentFile.lacksAccessLists(code, lists.support(item))
        else { throw FileOperationError.system(code) }
    }

    private static func hasAccessList(_ folder: String) -> Bool {
        guard let list = acl_get_file(folder, ACL_TYPE_EXTENDED) else { return false }
        acl_free(UnsafeMutableRawPointer(list))
        return true
    }

    /// Nil takes all rules away.
    private static func setAccessList(_ list: acl_t?, on item: Target, using lists: AccessLists) throws {
        guard let wanted = list ?? acl_init(0) else { throw FileOperationError.system(errno) }
        defer { if list == nil { acl_free(UnsafeMutableRawPointer(wanted)) } }
        try check(lists.set(item, wanted), at: item, using: lists)
    }

    /// Empty when there are no rules.
    private static func rulesText(_ list: acl_t?) -> String {
        var first: acl_entry_t?
        guard let list, acl_get_entry(list, ACL_FIRST_ENTRY.rawValue, &first) == 0,
              let text = acl_to_text(list, nil)
        else { return "" }
        defer { acl_free(text) }
        return String(cString: text)
    }

    private static func set(_ flags: UInt32, on item: Target, using setFlags: SetFlags) throws {
        let code = setFlags(item, flags)
        guard code == 0 else { throw FileOperationError.system(code) }
    }

    /// Gives `copy` exactly the `wanted` rules, none if nil. A locked copy is unlocked meanwhile.
    private static func setRules(
        _ wanted: acl_t?, on copy: Target, setting setFlags: SetFlags, lists: AccessLists
    ) throws {
        let now = try readAccessList(of: copy, using: lists)
        defer { if let now { acl_free(UnsafeMutableRawPointer(now)) } }
        if rulesText(wanted) == rulesText(now) { return }
        let flags = status(copy)?.st_flags ?? 0
        let isLocked = flags & lockFlags != 0
        if isLocked { try set(flags & ~lockFlags, on: copy, using: setFlags) }
        try setAccessList(wanted, on: copy, using: lists)
        if isLocked { try set(flags, on: copy, using: setFlags) }
    }

    /// Gives everything below a folder the rules of its original, links not followed. The copy's own folder is done
    /// once it is renamed.
    private static func copyRulesBelow(
        from original: String, to copy: String, setting setFlags: SetFlags, lists: AccessLists
    ) throws {
        guard let info = status(copy), info.st_mode & S_IFMT == S_IFDIR else { return }
        // Deepest first: a rule on a folder can shut out what it holds.
        for name in try FileManager.default.subpathsOfDirectory(atPath: copy).sorted(by: >) {
            let wanted = try readAccessList(of: .path(original + "/" + name), using: lists)
            defer { if let wanted { acl_free(UnsafeMutableRawPointer(wanted)) } }
            try setRules(wanted, on: .path(copy + "/" + name), setting: setFlags, lists: lists)
        }
    }

    /// Replaces the rules of an item of our own with one that lets it be renamed and removed.
    private static func allowRemoval(of item: Target, using lists: AccessLists = AccessLists()) throws {
        guard let rule = DocumentFile.mayDelete(user: lists.user) else { throw FileOperationError.system(errno) }
        defer { acl_free(UnsafeMutableRawPointer(rule)) }
        try setAccessList(rule, on: item, using: lists)
    }

    /// Removes a copy that still has its hidden name, whatever locks, permissions and access rules came with it.
    private static func remove(_ copy: String) {
        // Folders before what they hold, so that each can be read once it is opened up.
        var waiting = [copy]
        while let path = waiting.popLast() {
            guard let info = status(path) else { continue }
            if info.st_flags & lockFlags != 0 { lchflags(path, info.st_flags & ~lockFlags) }
            let rules = accessList(of: .path(path))
            if let rules { acl_free(UnsafeMutableRawPointer(rules)) }
            if rules != nil || hasAccessList((path as NSString).deletingLastPathComponent) {
                try? allowRemoval(of: .path(path))
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            if info.st_mode & S_IRWXU != S_IRWXU { chmod(path, info.st_mode | S_IRWXU) }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            waiting += names.map { path + "/" + $0 }
        }
        try? FileManager.default.removeItem(atPath: copy)
    }

    /// Copies to a hidden name in `folder` and has `publish` rename the copy, which returns its new path. The copy
    /// is free of locks and access rules until then. If anything fails before that, no hidden copy stays. Afterwards
    /// the copy stays in any case, and `isComplete` says whether it got its own rules and lock.
    private static func withCopy(
        of source: String, in folder: String, setting setFlags: SetFlags, lists: AccessLists,
        _ publish: (String) throws -> String
    ) throws -> (path: String, isComplete: Bool) {
        // Nothing can be renamed or removed in an append-only folder, so the copy would stay. A link is followed.
        var target = stat()
        if stat(folder, &target) == 0, target.st_flags & UInt32(UF_APPEND | SF_APPEND) != 0 {
            throw FileOperationError.locked((folder as NSString).lastPathComponent)
        }
        let wanted = try readAccessList(of: .path(source), using: lists)
        defer { if let wanted { acl_free(UnsafeMutableRawPointer(wanted)) } }

        let copy = folder + "/.markitdown-" + UUID().uuidString
        let published: String, flags: UInt32, isLocked: Bool, isOpened: Bool, info: stat?
        var file: Int32 = -1
        defer { if file >= 0 { close(file) } }
        do {
            try FileManager.default.copyItem(atPath: source, toPath: copy)
            flags = status(copy)?.st_flags ?? 0
            // Only a lock is touched: some drives refuse any change of flags.
            isLocked = flags & lockFlags != 0
            if isLocked { try set(flags & ~lockFlags, on: .path(copy), using: setFlags) }
            let copied = accessList(of: .path(copy))
            if let copied { acl_free(UnsafeMutableRawPointer(copied)) }
            isOpened = wanted != nil || copied != nil || hasAccessList(folder)
            if isOpened { try allowRemoval(of: .path(copy), using: lists) }
            try copyRulesBelow(from: source, to: copy, setting: setFlags, lists: lists)
            if isOpened || isLocked { file = open(copy, O_RDONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC) }
            info = status(copy)
            published = try publish(copy)
        } catch {
            remove(copy)
            throw error
        }

        // The rules and the lock come only now, since they could keep the copy from being renamed. By now its name may
        // stand for another program's item, so the name is used only where the copy could not be opened, and only
        // while it still means the copy.
        var isComplete = true
        func finish(_ step: (Target) throws -> Void) {
            do {
                if file >= 0 { return try step(.descriptor(file)) }
                guard let info, let now = status(published), same(info, now) else { return isComplete = false }
                try step(.path(published))
            } catch {
                isComplete = false
            }
        }
        // Rules first: a locked item takes no new ones.
        if isOpened { finish { try setRules(wanted, on: $0, setting: setFlags, lists: lists) } }
        if isLocked { finish { try set(flags, on: $0, using: setFlags) } }
        return (published, isComplete)
    }

    /// Of the item itself, a link not followed.
    private static func status(_ path: String) -> stat? { status(.path(path)) }

    private static func status(_ item: Target) -> stat? {
        var info = stat()
        let result = switch item {
        case .path(let path): lstat(path, &info)
        case .descriptor(let file): fstat(file, &info)
        }
        return result == 0 ? info : nil
    }

    private static func isLink(_ path: String) -> Bool { status(path).map { $0.st_mode & S_IFMT == S_IFLNK } ?? false }

    private static func same(_ a: stat, _ b: stat) -> Bool { a.st_dev == b.st_dev && a.st_ino == b.st_ino }

    private static func isInside(_ folder: String, _ ancestor: stat) throws -> Bool {
        let chain = selfAndAncestors(of: folder)
        // Empty only when the folder cannot be resolved.
        guard !chain.isEmpty else { throw FileOperationError.system(errno) }
        return chain.contains { same($0, ancestor) }
    }

    /// The folder and every folder around it, links resolved.
    static func selfAndAncestors(of folder: String) -> [stat] {
        guard let resolved = realpath(folder, nil) else { return [] }
        defer { free(resolved) }
        var path = String(cString: resolved)
        var chain: [stat] = []
        while true {
            if let info = status(path) { chain.append(info) }
            if path == "/" { return chain }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    private static func item(_ path: String) -> URL {
        let isFolder = status(path).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false
        return URL(filePath: path, directoryHint: isFolder ? .isDirectory : .notDirectory)
    }
}
