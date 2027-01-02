import CryptoKit
import Foundation

/// A mirror of one project, where TeX runs. Only the app's own folder is ever written.
///
/// It holds links to the project's files, real files for text that is not saved yet, and copies of what TeX may
/// write over. Everything here is removed or written through a folder opened without following any link.
public final class TeXWorkFolder: @unchecked Sendable {   // used by one compile at a time
    public enum Failure: Error, Equatable { case tooManyFiles(Int), mainIsGone, notOurs }

    public struct Synced: Equatable, Sendable {
        /// Paths below the project's root.
        public var changed: Set<String>
        /// Of a flat project, which the sandbox can't be given as a folder: the files the mirror links to.
        public var flatFiles: [String]
    }

    private struct Owner: Codable, Equatable { let root: String, main: String }

    /// What the mirror holds under one name, and what that was made from.
    private struct Entry: Equatable {
        enum Kind: Equatable { case link(String), copy(String), text(Data) }
        let kind: Kind
        var size: off_t = 0, seconds = 0, nanoseconds = 0
    }

    private static let madeAnew: Set = ["fls", "synctex", "fdb_latexmk"]
    /// TeX writes the main file's own. Another, such as a log the document lists, is taken as a copy.
    private static let madeForMain: Set = ["aux", "log"]
    /// What TeX and its packages write: a link there could not be written through, which ends the run.
    private static let copied: Set = [
        "acn", "acr", "alg", "aux", "bbl", "bcf", "blg", "bmt", "brf", "dvi", "glg", "glo", "gls", "glsdefs", "idx",
        "ilg", "ind", "ist", "loa", "lof", "log", "lol", "lot", "lox", "maf", "mtc", "nav", "nlo", "nls", "out",
        "ptc", "slg", "slo", "sls", "snm", "tdo", "thm", "toc", "vrb", "xdv",
    ]
    /// Sources a document can write itself, as `filecontents` does.
    public static let sources: Set = ["tex", "ltx", "bib", "sty", "cls", "bst"]

    public let files: URL        // the mirror; its real path, as TeX reports it
    public let shown: URL        // finished PDFs with their SyncTeX
    /// LuaLaTeX's font cache, the project's own. Whoever runs TeX makes it: a document may leave a link in its place.
    public let fonts: URL
    /// What TeX is given instead of the main file, when it would read that one's name as something else.
    public private(set) var mainAlias: String?
    var fileLimit = 5_000
    /// Files TeX was found to write that no list here names, by path below the root. They are taken as copies.
    private var written: Set<String> = []

    private let project: TeXProject
    private let place: URL
    /// The app's `TeX` folder, which is never part of a project.
    private let own: String
    private let root: String
    /// The main file, below the root.
    private let main: String

    private var entries: [String: Entry] = [:]
    private var folders: Set<String> = []
    /// Kept until a sync ends, so that a stopped one loses none.
    private var unreported: Set<String> = []
    private var isFirst = true
    /// The last run did not end, so the copies TeX writes over may be cut off.
    private var isCutOff = false

    public init(for project: TeXProject, in support: URL) throws {
        self.project = project
        root = FileID(project.root).path
        main = Self.path(project.main.path, below: root) ?? project.main.url.lastPathComponent
        let tex = support.appending(path: "TeX")
        try FileManager.default.createDirectory(at: tex.appending(path: "Work"), withIntermediateDirectories: true)
        own = FileID(tex).path
        let key = SHA256.hash(data: Data("\(root)\0\(project.main.path)".utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        place = URL(filePath: own, directoryHint: .isDirectory).appending(path: "Work/\(key)", directoryHint: .isDirectory)
        files = place.appending(path: "files", directoryHint: .isDirectory)
        shown = place.appending(path: "shown", directoryHint: .isDirectory)
        fonts = place.appending(path: "fonts", directoryHint: .isDirectory)

        let owner = Owner(root: root, main: project.main.path), record = place.appending(path: "owner.json")
        if mkdir(place.path, 0o700) == 0 {
            do {
                try JSONEncoder().encode(owner).write(to: record, options: .atomic)
            } catch {
                // Without its record the folder would be refused from now on. It is new, and empty.
                rmdir(place.path)
                throw error
            }
        } else {
            guard Self.isFolder(place), let saved = try? Data(contentsOf: record),
                  (try? JSONDecoder().decode(Owner.self, from: saved)) == owner else { throw Failure.notOurs }
        }
        for folder in [files, shown] {
            mkdir(folder.path, 0o700)
            guard Self.isFolder(folder) else { throw Failure.notOurs }
        }
    }

    /// The main file's folder in the mirror: TeX's current folder.
    public var start: URL {
        let folder = (main as NSString).deletingLastPathComponent
        return folder.isEmpty ? files : files.appending(path: folder, directoryHint: .isDirectory)
    }

    public var mainName: String { project.main.url.lastPathComponent }

    /// `texts` is what is not saved yet. Stops between files when `isStopped` says so.
    public func sync(texts: [FileID: Data], allowsMany: Bool, isStopped: () -> Bool) throws -> Synced {
        func check() throws { if isStopped() { throw CancellationError() } }
        guard Self.isFolder(place), Self.isFolder(files) else { throw Failure.notOurs }
        isCutOff = isUnfinished
        var info = stat()
        guard texts[project.main] != nil
            || stat(project.main.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG else { throw Failure.mainIsGone }

        var (wanted, below, _) = try FileID.withoutDownloading {
            try look(upTo: allowsMany ? .max : fileLimit, check)
        }
        let isBelow = Set(below)
        for (file, text) in texts {
            guard project.contains(file), let path = Self.path(file.path, below: root), !isMadeAnew(path),
                  !isBelow.contains(path) else { continue }
            let folder = (path as NSString).deletingLastPathComponent
            if folder.isEmpty || isBelow.contains(folder) { wanted[path] = Entry(kind: .text(text)) }
        }

        if isFirst {
            try removeLinks(in: "", keeping: wanted, check)
            isFirst = false
        }
        // First what is gone, so that a file can take a folder's place and the other way round.
        for path in entries.keys.filter({ wanted[$0] == nil }) {
            try check()
            remove(path)
            entries[path] = nil
            unreported.insert(path)
        }
        // One that TeX made would stay for ever and win over what the document says now.
        try removeMade(in: "", keeping: wanted, check)
        for path in folders.subtracting(below).sorted(by: { $0.utf8.count > $1.utf8.count }) {
            // Only an empty one goes: what TeX made in it stays.
            if inParent(of: path, { unlinkat($0, $1, AT_REMOVEDIR) }) == 0 { folders.remove(path) }
        }

        for path in below {
            try check()
            _ = inParent(of: path) { parent, name in
                if Self.type(of: name, in: parent) == S_IFLNK { unlinkat(parent, name, 0) }
                mkdirat(parent, name, 0o700)
                if Self.type(of: name, in: parent) == S_IFDIR { folders.insert(path) }
            }
        }
        for (path, entry) in wanted.sorted(by: { $0.key < $1.key }) {
            try check()
            guard FileID.withoutDownloading({ put(entry, at: path) }) else { continue }
            if entries[path] != entry { unreported.insert(path) }
            entries[path] = entry
        }

        mainAlias = Self.needsAlias(mainName) ? makeAlias() : nil

        defer { unreported = [] }
        let linked = entries.values.compactMap { entry -> String? in
            guard case .link(let target) = entry.kind, Self.path(target, below: files.path) == nil else { return nil }
            return target
        }
        return Synced(changed: unreported, flatFiles: project.isFlat ? linked.sorted() : [])
    }

    /// From a path TeX names, absolute or relative to `start`, to the project's file. Nil for TeX's own files and
    /// made ones.
    public func original(of path: String) -> FileID? {
        guard !path.isEmpty else { return nil }
        let full = path.hasPrefix("/") ? path : start.path + "/" + path
        // A link in the mirror leads to the project, everything else stays in the mirror.
        let found = FileID(URL(filePath: full)).path
        guard let below = Self.path(found, below: files.path) ?? Self.path(found, below: root),
              entries[below] != nil else { return nil }
        return FileID(URL(filePath: root).appending(path: below))
    }

    public func mirrored(_ file: FileID) -> URL? {
        guard let path = Self.path(file.path, below: root), entries[path] != nil else { return nil }
        return files.appending(path: path, directoryHint: .notDirectory)
    }

    /// The name TeX and SyncTeX have for a file of the project. Nil before the first sync and for one the mirror
    /// doesn't hold.
    public func texPath(of file: FileID) -> String? {
        if let mainAlias, file == project.main { return start.appending(path: mainAlias).path }
        return mirrored(file)?.path
    }

    // MARK: - After a run that did not end

    /// Set while TeX runs, and so left by a run that did not get to its end, the app's own end included. TeX can't
    /// write the folder it is in.
    public var isUnfinished: Bool {
        get { access(unfinished, F_OK) == 0 }
        set {
            if newValue {
                let descriptor = open(unfinished, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
                if descriptor >= 0 { close(descriptor) }
            } else {
                unlink(unfinished)
            }
        }
    }

    private var unfinished: String { place.appending(path: "unfinished").path }

    /// Removes what TeX made in the mirror, which may be cut off. What the sync put there stays, TeX's changes to
    /// the copies included. For after a sync, which is what says which is which.
    public func clearMade() {
        guard !isFirst, Self.isFolder(files) else { return }
        clearMade(in: "")
    }

    private func clearMade(in folder: String) {
        let full = folder.isEmpty ? files.path : (files.path as NSString).appendingPathComponent(folder)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: full)) ?? [] {
            let path = folder.isEmpty ? name : folder + "/" + name
            let type = inParent(of: path) { Self.type(of: $1, in: $0) }
            if type == S_IFDIR, path != ".tmp" {
                clearMade(in: path)
            } else if type == S_IFREG, entries[path] == nil {
                remove(path)
            }
        }
    }

    private func removeMade(in folder: String, keeping wanted: [String: Entry], _ check: () throws -> Void) throws {
        let full = folder.isEmpty ? files.path : (files.path as NSString).appendingPathComponent(folder)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: full)) ?? [] {
            try check()
            let path = folder.isEmpty ? name : folder + "/" + name
            let type = inParent(of: path) { Self.type(of: $1, in: $0) }
            if type == S_IFDIR, path != ".tmp" {
                try removeMade(in: path, keeping: wanted, check)
            } else if type == S_IFREG, wanted[path] == nil,
                      Self.sources.contains((path as NSString).pathExtension.lowercased()) {
                remove(path)
            }
        }
    }

    /// For a link TeX could not write through: puts a copy of the project's file in its place, now and from here
    /// on. `path` is as TeX names it. False when there is no such link.
    public func takeCopy(of texPath: String) -> Bool {
        let full = texPath.hasPrefix("/") ? texPath : start.path + "/" + texPath
        guard let path = Self.path((full as NSString).standardizingPath, below: files.path)
                ?? Self.path(full, below: files.path),
              let entry = entries[path], case .link(let source) = entry.kind,
              Self.path(source, below: files.path) == nil else { return false }
        let copy = Entry(kind: .copy(source), size: entry.size, seconds: entry.seconds, nanoseconds: entry.nanoseconds)
        guard FileID.withoutDownloading({ put(copy, at: path) }) else { return false }
        entries[path] = copy
        written.insert(path)
        return true
    }

    // MARK: - The main file's other name

    /// TeX reads these as something other than a name.
    private static func needsAlias(_ name: String) -> Bool {
        name.contains { "%~\\".contains($0) } || name.contains("  ") || name.contains("^^")
            || name.hasPrefix(" ") || name.hasSuffix(" ")
    }

    /// A link with a plain name beside the main file, in TeX's current folder.
    private func makeAlias() -> String? {
        guard entries[main] != nil else { return nil }
        let folder = (main as NSString).deletingLastPathComponent
        let target = (files.path as NSString).appendingPathComponent(main)
        for number in 0..<100 {
            let name = "mid-main\(number == 0 ? "" : "-\(number)").tex"
            let path = folder.isEmpty ? name : folder + "/" + name
            // A name the project has is the project's.
            guard entries[path] == nil else { continue }
            let isMade = inParent(of: path) { parent, name in
                if Self.type(of: name, in: parent) == S_IFLNK { unlinkat(parent, name, 0) }
                return symlinkat(target, parent, name) == 0
            }
            if isMade == true { return name }
        }
        return nil
    }

    // MARK: - The project, which is only read

    /// The files wanted in the mirror and the folders, parents first, by their paths below the root.
    private func look(upTo limit: Int, _ check: () throws -> Void) throws
        -> ([String: Entry], [String], count: Int) {
        var wanted: [String: Entry] = [:], below: [String] = [], count = 0, next = 0
        var folder = ""
        while true {
            let full = folder.isEmpty ? root : (root as NSString).appendingPathComponent(folder)
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: full)) ?? []).sorted() {
                try check()
                let path = folder.isEmpty ? name : folder + "/" + name
                let source = (full as NSString).appendingPathComponent(name)
                var info = stat()
                guard lstat(source, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    if !project.isFlat, isMirrored(path, isFolder: true), source != own { below.append(path) }
                case S_IFREG:
                    count += 1
                    guard path != ".tmp", !isMadeAnew(path) else { continue }
                    let time = info.st_mtimespec
                    wanted[path] = Entry(kind: isCopied(path) ? .copy(source) : .link(source), size: info.st_size,
                                         seconds: time.tv_sec, nanoseconds: time.tv_nsec)
                case S_IFLNK:
                    // One that stays inside leads to the same place in the mirror; any other is left out.
                    let target = FileID(URL(filePath: source)).path
                    var end = stat()
                    guard let inside = Self.path(target, below: root), stat(target, &end) == 0,
                          isMirrored(inside, isFolder: end.st_mode & S_IFMT == S_IFDIR),
                          isMirrored(path, isFolder: end.st_mode & S_IFMT == S_IFDIR), !isMadeAnew(path)
                    else { continue }
                    count += 1
                    wanted[path] = Entry(kind: .link((files.path as NSString).appendingPathComponent(inside)))
                default:
                    continue
                }
            }
            // Said at once: what is over the limit may be a whole disk.
            if count > limit { throw Failure.tooManyFiles(count) }
            guard next < below.count else { return (wanted, below, count) }
            folder = below[next]
            next += 1
        }
    }

    /// Hidden folders and `node_modules` are left out, unless the main file is in them; a flat project has no
    /// folders at all.
    private func isMirrored(_ path: String, isFolder: Bool) -> Bool {
        var names = path.split(separator: "/")
        if project.isFlat { return names.count == 1 && !isFolder && path != ".tmp" }
        if !isFolder { names.removeLast() }
        var folder = ""
        for name in names {
            folder += folder.isEmpty ? String(name) : "/" + name
            if name.hasPrefix(".") || name == "node_modules", !main.hasPrefix(folder + "/") { return false }
        }
        // `.tmp` is where TeX is given its temporary folder.
        return path != ".tmp"
    }

    /// TeX makes these anew, so the project's are left out.
    private func isMadeAnew(_ path: String) -> Bool {
        // Without case, as the disk takes it.
        let path = path.lowercased()
        let stem = (main as NSString).deletingPathExtension.lowercased()
        let name = path as NSString
        return path == stem + ".pdf" || path.hasSuffix(".synctex.gz") || Self.madeAnew.contains(name.pathExtension)
            || Self.madeForMain.contains(name.pathExtension) && name.deletingPathExtension == stem
    }

    private func isCopied(_ path: String) -> Bool {
        if written.contains(path) { return true }
        let path = path.lowercased()
        // The last two are biblatex's and REVTeX's own databases.
        return path.hasSuffix(".run.xml") || path.hasSuffix("-blx.bib") || path.hasSuffix("notes.bib")
            || Self.copied.contains((path as NSString).pathExtension)
    }

    // MARK: - The mirror, the only thing written

    /// Runs `body` with the mirror's folder that holds `path`, reached without following any link, so that nothing
    /// is ever removed or written outside the mirror.
    private func inParent<T>(of path: String, _ body: (Int32, String) -> T) -> T? {
        var names = path.split(separator: "/").map(String.init)
        guard !names.isEmpty, !names.contains("."), !names.contains("..") else { return nil }
        let last = names.removeLast()
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var folder = open(files.path, flags)
        for name in names where folder >= 0 {
            let next = openat(folder, name, flags)
            close(folder)
            folder = next
        }
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        return body(folder, last)
    }

    /// A link itself, never what it leads to; a folder stays.
    private func remove(_ path: String) {
        _ = inParent(of: path) { parent, name in
            let type = Self.type(of: name, in: parent)
            if type == S_IFLNK || type == S_IFREG { unlinkat(parent, name, 0) }
        }
    }

    /// What an earlier run of the app left: only its links are surely the mirror's.
    private func removeLinks(in folder: String, keeping wanted: [String: Entry], _ check: () throws -> Void) throws {
        let full = folder.isEmpty ? files.path : (files.path as NSString).appendingPathComponent(folder)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: full)) ?? [] {
            try check()
            let path = folder.isEmpty ? name : folder + "/" + name
            let type = inParent(of: path) { Self.type(of: $1, in: $0) }
            if type == S_IFLNK, wanted[path] == nil {
                remove(path)
            } else if type == S_IFDIR, path != ".tmp" {
                try removeLinks(in: path, keeping: wanted, check)
            }
        }
    }

    /// True when the mirror holds `entry` at `path`.
    private func put(_ entry: Entry, at path: String) -> Bool {
        inParent(of: path) { parent, name in
            let type = Self.type(of: name, in: parent)
            switch entry.kind {
            case .link(let target):
                if type == S_IFLNK, Self.link(name, in: parent) == target { return true }
            case .copy:
                // TeX may have written over it: it stays until the project's changes.
                if type == S_IFREG, entries[path] == entry, !isCutOff { return true }
            case .text:
                break
            }
            // Only an empty folder gives way.
            if type == S_IFDIR, unlinkat(parent, name, AT_REMOVEDIR) != 0 { return false }
            // Made beside and moved over, which replaces a link instead of writing through it.
            let temporary = ".mid-\(UUID().uuidString)"
            if Self.make(entry.kind, temporary, in: parent), renameat(parent, temporary, parent, name) == 0 {
                return true
            }
            unlinkat(parent, temporary, 0)
            return false
        } ?? false
    }

    private static func make(_ kind: Entry.Kind, _ name: String, in folder: Int32) -> Bool {
        switch kind {
        case .link(let target):
            return symlinkat(target, folder, name) == 0
        case .text(let text):
            return write(text, name, in: folder)
        case .copy(let source):
            // A clone where the disk can.
            if clonefileat(AT_FDCWD, source, folder, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 {
                let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard descriptor >= 0 else { return false }
                defer { close(descriptor) }
                // A locked or read-only file of the project must not be so here: TeX writes over it.
                return fchflags(descriptor, 0) == 0 && fchmod(descriptor, 0o600) == 0
            }
            guard let contents = try? Data(contentsOf: URL(filePath: source)) else { return false }
            return write(contents, name, in: folder)
        }
    }

    private static func write(_ data: Data, _ name: String, in folder: Int32) -> Bool {
        let descriptor = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return (try? handle.write(contentsOf: data)) != nil
    }

    private static func type(of name: String, in folder: Int32) -> mode_t? {
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info.st_mode & S_IFMT : nil
    }

    private static func link(_ name: String, in folder: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let length = buffer.withUnsafeMutableBytes { readlinkat(folder, name, $0.baseAddress!, $0.count) }
        return length < 0 ? nil : String(decoding: buffer.prefix(length), as: UTF8.self)
    }

    private static func isFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// `path` without `folder` in front; nil when it is not inside.
    private static func path(_ path: String, below folder: String) -> String? {
        let folder = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(folder) ? String(path.dropFirst(folder.count)) : nil
    }
}
