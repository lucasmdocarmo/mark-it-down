import Foundation

public enum TeXEngine: String, Codable, CaseIterable, Sendable { case pdflatex, xelatex, lualatex, tectonic }
public enum TeXTrigger: String, Codable, CaseIterable, Sendable { case automatic, onSave, byHand }

/// What the owner chose for one project. Kept in `AppSession.texProjects`, by main file.
public struct TeXSettings: Codable, Equatable, Sendable {
    /// Nil: as the document says.
    public var engine: TeXEngine?
    public var trigger = TeXTrigger.automatic
    /// Include the Folder Above, once per level.
    public var levelsAbove = 0
    public var allowsManyFiles = false

    public init(engine: TeXEngine? = nil, trigger: TeXTrigger = .automatic, levelsAbove: Int = 0,
                allowsManyFiles: Bool = false) {
        self.engine = engine
        self.trigger = trigger
        self.levelsAbove = levelsAbove
        self.allowsManyFiles = allowsManyFiles
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        engine = saved.value(.engine, or: engine)
        trigger = saved.value(.trigger, or: trigger)
        levelsAbove = max(saved.value(.levelsAbove, or: levelsAbove), 0)
        allowsManyFiles = saved.value(.allowsManyFiles, or: allowsManyFiles)
    }
}

/// The files a document is made of: the main file's folder and what is below it.
public struct TeXProject: Equatable, Sendable {
    public let main: FileID
    /// The main file's folder, or `levelsAbove` above it.
    public let root: URL
    /// The root is the home folder, Desktop, Documents or Downloads, or holds them: no subfolders.
    public let isFlat: Bool

    public init(main: FileID, settings: TeXSettings, home: URL) {
        let home = FileID(home), flat = Self.flatFolders(home: home)
        func isWhole(_ folder: String) -> Bool { Self.isFlat(FileID(path: folder), home: home, among: flat) }

        var root = (main.path as NSString).deletingLastPathComponent
        for _ in 0..<max(settings.levelsAbove, 0) {
            let above = (root as NSString).deletingLastPathComponent
            guard !isWhole(root), !isWhole(above) else { break }
            root = above
        }
        self.main = main
        self.root = URL(filePath: root, directoryHint: .isDirectory)
        isFlat = isWhole(root)
    }

    static func flatFolders(home: FileID) -> Set<String> {
        Set(["Desktop", "Documents", "Downloads", "Library"].map { FileID(home.url.appending(path: $0)).path }
            + [home.path, "/", "/Volumes"])
    }

    /// Never a whole project and never walked, which is slow and brings up the system's privacy questions: the
    /// folders of `flatFolders`, and what holds the home folder.
    static func isFlat(_ folder: FileID, home: FileID, among flat: Set<String>) -> Bool {
        // The root of another disk, too, may hold any number of files.
        flat.contains(folder.path) || (folder.path as NSString).deletingLastPathComponent == "/Volumes"
            || home.isBelow(folder)
    }

    public func contains(_ file: FileID) -> Bool {
        let folder = FileID(root)
        return isFlat ? (file.path as NSString).deletingLastPathComponent == folder.path : file.isBelow(folder)
    }
}

public enum TeXMain: Equatable, Sendable {
    case found(FileID)
    /// The PDF side asks.
    case several([FileID])
    case none
    /// `% !TeX root` leads above the folder; asked first.
    case above(FileID)
}

/// Finds the file to compile. Off the main thread; keeps what it read by path, size and time of change.
public struct TeXFinder: Sendable {
    private static let fileLimit = 5_000

    private struct Read: Sendable {
        let size: off_t, seconds: Int, nanoseconds: Int
        let source: TeXSource
    }

    private var cache: [FileID: Read] = [:]

    private let home: FileID
    private let flat: Set<String>

    public init(home: URL) {
        self.home = FileID(home)
        flat = TeXProject.flatFolders(home: self.home)
    }

    /// `texts` holds what is typed and not yet saved, which counts over the disk.
    public mutating func main(of file: FileID, in folder: URL, chosen: FileID?, texts: [FileID: Data]) -> TeXMain {
        if let chosen, Self.isFile(chosen) { return .found(chosen) }
        let folder = FileID(folder), own = source(file, texts)
        if let line = own?.root, let root = Self.named(line, from: Self.parent(file)),
           TextKind.isTeX(root.url.lastPathComponent), Self.isFile(root) {
            return root.isBelow(folder) ? .found(root) : .above(root)
        }
        if own?.isMain == true { return .found(file) }
        return includer(of: file, in: folder, texts)
    }

    private mutating func includer(of file: FileID, in folder: FileID, _ texts: [FileID: Data]) -> TeXMain {
        var sources: [FileID: TeXSource] = [:]
        let (start, deeper) = place(toLookFrom: folder, for: file)
        for found in Self.sources(below: start, deeper: deeper) { sources[found] = source(found, texts) }
        var targets: [String: FileID] = [:]

        /// What `start` includes, directly or through others. A name counts from the folder of `start`, as TeX
        /// takes it, or from the including file's, as `\subimport` does.
        func closure(of start: FileID) -> Set<FileID> {
            var seen: Set<FileID> = [], waiting = [start]
            while let next = waiting.popLast() {
                for written in sources[next]?.includes ?? [] {
                    for base in Set([Self.parent(start), Self.parent(next)]) {
                        let key = base + "\0" + written
                        if targets[key] == nil {
                            let names = TextKind.isTeX(written) ? [written] : [written + ".tex", written]
                            targets[key] = names.lazy.compactMap { Self.named($0, from: base) }
                                .first { sources[$0] != nil }
                        }
                        if let target = targets[key], seen.insert(target).inserted { waiting.append(target) }
                    }
                }
            }
            return seen.subtracting([start])
        }

        func including(_ roots: [FileID]) -> [FileID] {
            roots.filter { $0 != file && closure(of: $0).contains(file) }.sorted { $0.path < $1.path }
        }

        var found = including(sources.keys.filter { sources[$0]?.isMain == true })
        if found.isEmpty {
            // The class may stand in a file that the main one includes.
            let included = sources.keys.reduce(into: Set<FileID>()) { $0.formUnion(closure(of: $1)) }
            found = including(sources.keys.filter { !included.contains($0) })
        }
        let named = found.filter { $0.url.lastPathComponent.lowercased() == "main.tex" }
        if named.count == 1 { return .found(named[0]) }
        return found.count > 1 ? .several(found) : found.first.map(TeXMain.found) ?? .none
    }

    /// `folder`, or where it is flat, the first folder on the way from it to `file` that is not. A file lying
    /// directly in a flat folder, or outside the flat `folder`, has only the files beside it looked at.
    private func place(toLookFrom folder: FileID, for file: FileID) -> (FileID, deeper: Bool) {
        func isFlat(_ folder: FileID) -> Bool { TeXProject.isFlat(folder, home: home, among: flat) }
        guard isFlat(folder) else { return (folder, true) }
        let parent = FileID(path: Self.parent(file))
        if file.isBelow(folder) {
            var next = folder.path
            for name in parent.path.split(separator: "/").dropFirst(folder.path.split(separator: "/").count) {
                next = (next as NSString).appendingPathComponent(String(name))
                if !isFlat(FileID(path: next)) { return (FileID(path: next), true) }
            }
        }
        return (parent, false)
    }

    /// The `.tex` and `.ltx` files below `folder`, the nearest first. Links are not followed: what they lead to is
    /// found where it is, if it is inside.
    private static func sources(below folder: FileID, deeper: Bool) -> [FileID] {
        FileID.withoutDownloading {
            var found: [FileID] = [], folders = [folder.path], seen = 0, next = 0
            while next < folders.count, seen < fileLimit {
                let parent = folders[next]
                next += 1
                let names = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
                for name in names.sorted() where !name.hasPrefix(".") && name != "node_modules" {
                    let path = (parent as NSString).appendingPathComponent(name)
                    var info = stat()
                    guard lstat(path, &info) == 0 else { continue }
                    if info.st_mode & S_IFMT == S_IFDIR {
                        if deeper { folders.append(path) }
                    } else if info.st_mode & S_IFMT == S_IFREG {
                        seen += 1
                        if TextKind.isTeX(name) { found.append(FileID(path: path)) }
                        if seen == fileLimit { break }
                    }
                }
            }
            return found
        }
    }

    private mutating func source(_ file: FileID, _ texts: [FileID: Data]) -> TeXSource? {
        if let text = texts[file] { return TeXSource(text) }
        var info = stat()
        guard stat(file.path, &info) == 0, TextKind.mayRead(info) else { return nil }
        let time = info.st_mtimespec
        if let read = cache[file], read.size == info.st_size, read.seconds == time.tv_sec,
           read.nanoseconds == time.tv_nsec {
            return read.source
        }
        // Non-blocking, in case a pipe has taken the file's place.
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let data = try? handle.read(upToCount: TeXSource.limit) ?? Data() else { return nil }
        let source = TeXSource(data)
        cache[file] = Read(size: info.st_size, seconds: time.tv_sec, nanoseconds: time.tv_nsec, source: source)
        return source
    }

    private static func parent(_ file: FileID) -> String { (file.path as NSString).deletingLastPathComponent }

    private static func named(_ name: String, from folder: String) -> FileID? {
        let path = name.hasPrefix("/") ? name : (folder as NSString).appendingPathComponent(name)
        let file = FileID(URL(filePath: path))
        if isFile(file) || !(name as NSString).pathExtension.isEmpty { return file }
        return FileID(URL(filePath: path + ".tex"))
    }

    private static func isFile(_ file: FileID) -> Bool {
        var info = stat()
        return stat(file.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
}
