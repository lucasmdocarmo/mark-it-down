import Foundation

/// What a LaTeX project holds, for the sidebar and for completion.
public struct TeXIndex: Equatable, Sendable {
    static let mostLabels = 20_000, mostCites = 20_000, mostFiles = 5_000, mostSections = 5_000
    static let mostMacros = 500, mostCommands = 5_000, mostEnvironments = 500
    static let longestText = 200, longestBody = 500
    static let fileLimit = 20 << 20

    public struct Section: Equatable, Sendable {
        /// 1 for `\part` to 6 for `\paragraph` and `\subparagraph`.
        public var level: Int
        public var title: String
        public var file: FileID
        /// Counted from 0.
        public var line: Int
    }

    public struct Cite: Equatable, Sendable {
        public var key: String, title: String, author: String, year: String
    }

    /// From `line` of `file` on, the reader is in `section`, until the file's next mark. Nil: before the first.
    struct Mark: Equatable, Sendable {
        var file: FileID, line: Int, section: Int?
    }

    public var labels: [String] = []
    public var cites: [Cite] = []
    /// TeX files, pictures and `.bib` files, as seen from the main file's folder.
    public var files: [String] = []
    /// In the order of the document.
    public var sections: [Section] = []
    /// By name with its backslash, in KaTeX's form.
    public var macros: [String: String] = [:]
    /// Without backslashes.
    public var commands: [String] = []
    public var environments: [String] = []
    var marks: [Mark] = []

    public init() {}

    /// Whether `file` is part of the document.
    public func reaches(_ file: FileID) -> Bool { marks.contains { $0.file == file } }

    /// The index in `sections` of the one that `line` of `file` is in.
    public func section(at file: FileID, line: Int) -> Int? {
        marks.last { $0.file == file && $0.line <= line }?.section
    }

    /// Where each line of `text` starts, as the page counts: UTF-16 units, with "\n" between lines.
    public static func lineStarts(_ text: String) -> [Int] {
        var starts = [0], offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 10 { starts.append(offset) }
        }
        return starts
    }

    /// The line, from 0, that has `offset`.
    public static func line(of offset: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] <= offset { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    /// Which lists of what completion offers are not those of `before`, by their names in bridge.ts.
    public func changedWords(since before: TeXIndex?) -> Set<String> {
        var changed: Set<String> = []
        if labels != before?.labels { changed.insert("labels") }
        if cites != before?.cites { changed.insert("cites") }
        if files != before?.files { changed.insert("files") }
        if macros != before?.macros { changed.insert("macros") }
        if commands != before?.commands { changed.insert("commands") }
        if environments != before?.environments { changed.insert("environments") }
        return changed
    }
}

/// Reads a project into a `TeXIndex`. Off the main thread; a file is read again only when its size or time of change
/// are others, or what is typed in it.
public struct TeXIndexer: Sendable {
    private struct Stamp: Equatable, Sendable { var size: off_t, seconds: Int, nanoseconds: Int }
    private enum Version: Equatable, Sendable { case disk(Stamp), typed(Data) }
    private struct Read: Sendable { var version: Version, items: [TeXItem] }

    private var cache: [FileID: Read] = [:]
    /// What the index being made has asked for. The rest of the cache is dropped after it.
    private var used: [FileID: Read] = [:]

    public init() {}

    /// `texts` holds what is typed and not yet saved, which counts over the disk.
    public mutating func index(_ project: TeXProject, texts: [FileID: Data]) -> TeXIndex {
        FileID.withoutDownloading { read(project, texts) }
    }

    /// One file of no known project: nothing it names is read.
    public mutating func index(alone file: FileID, data: Data) -> TeXIndex {
        var made = Making()
        made.mark(file, 0)
        for item in items(file, [file: data], .tex) { made.take(item, of: file) }
        cache = used
        used = [:]
        return made.index
    }

    private mutating func read(_ project: TeXProject, _ texts: [FileID: Data]) -> TeXIndex {
        var made = Making()
        let found = Self.files(of: project)
        let folder = (project.main.path as NSString).deletingLastPathComponent
        made.index.files = found.named.prefix(TeXIndex.mostFiles).map { Self.path(of: $0, from: folder) }

        // The project's own packages first, so that the document's definitions count over theirs.
        for file in found.styles {
            for item in items(file, texts, .tex) { made.define(item) }
        }

        // The files in the order TeX meets them. A stack of its own: a file's depth is the owner's to choose.
        var seen: Set<FileID> = [project.main]
        var open: [(file: FileID, items: [TeXItem], next: Int)] = [(project.main, items(project.main, texts, .tex), 0)]
        made.mark(project.main, 0)
        while let last = open.indices.last {
            let (file, list, next) = open[last]
            guard next < list.count else {
                open.removeLast()
                // Back in the including file, behind the line that included this one.
                if let outer = open.last { made.mark(outer.file, outer.items[outer.next - 1].line) }
                continue
            }
            open[last].next += 1
            let item = list[next]
            guard case .include(let written) = item.what else {
                made.take(item, of: file)
                continue
            }
            guard let target = included(written, by: file, in: project, texts), seen.insert(target).inserted
            else { continue }
            made.mark(target, 0)
            open.append((target, items(target, texts, .tex), 0))
        }

        for file in found.bibliographies {
            for item in items(file, texts, .bib) { made.take(item, of: file) }
        }
        cache = used
        used = [:]
        return made.index
    }

    /// As TeX takes the name, from the main file's folder, or as `\subimport` does, from the including one's.
    private func included(_ written: String, by file: FileID, in project: TeXProject,
                          _ texts: [FileID: Data]) -> FileID? {
        for base in [project.main, file].map({ ($0.path as NSString).deletingLastPathComponent }) {
            for name in TextKind.isTeX(written) ? [written] : [written + ".tex", written] {
                let path = name.hasPrefix("/") ? name : (base as NSString).appendingPathComponent(name)
                let target = FileID(URL(filePath: path))
                // Nothing outside the project is read, whatever a document names.
                guard project.contains(target) else { continue }
                var info = stat()
                if texts[target] != nil || stat(target.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG {
                    return target
                }
            }
        }
        return nil
    }

    private enum Kind { case tex, bib }

    private mutating func items(_ file: FileID, _ texts: [FileID: Data], _ kind: Kind) -> [TeXItem] {
        func parse(_ data: Data) -> [TeXItem] {
            var bytes = [UInt8](data.prefix(TeXIndex.fileLimit))
            // Decoded as the editor does on opening, so that what is taken from a list matches the source.
            // Not a file cut at the limit, where half a character would make UTF-8 look like something else.
            let encoding = TextCodec.detect(data)
            if encoding != .utf8, encoding != .utf8BOM, data.count < TeXIndex.fileLimit,
               let units = try? TextCodec.decode(data, as: encoding) {
                bytes = Array(String(decoding: units, as: UTF16.self).utf8)
            }
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
            return kind == .tex ? TeXReader.tex(bytes) : TeXReader.bib(bytes)
        }
        let version: Version
        var info = stat()
        if let text = texts[file] {
            version = .typed(text)
        } else {
            guard stat(file.path, &info) == 0, TextKind.mayRead(info) else { return [] }
            let time = info.st_mtimespec
            version = .disk(Stamp(size: info.st_size, seconds: time.tv_sec, nanoseconds: time.tv_nsec))
        }
        if let read = cache[file], read.version == version {
            used[file] = read
            return read.items
        }
        var data = texts[file]
        if data == nil {
            // Non-blocking, in case a pipe has taken the file's place.
            let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { return [] }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            data = try? handle.read(upToCount: TeXIndex.fileLimit) ?? Data()
        }
        guard let data else { return [] }
        let read = Read(version: version, items: parse(data))
        used[file] = read
        return read.items
    }

    private static let pictures: Set = ["pdf", "png", "jpg", "jpeg", "eps"]

    /// The project's files by what they are for. Links are not followed, and a flat folder has no folders below.
    private static func files(of project: TeXProject) -> (named: [FileID], styles: [FileID], bibliographies: [FileID]) {
        var named: [FileID] = [], styles: [FileID] = [], bibliographies: [FileID] = []
        var folders = [FileID(project.root).path], next = 0, seen = 0
        while next < folders.count, seen < TeXIndex.mostFiles {
            let parent = folders[next]
            next += 1
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).sorted()
            let stems = Set(names.filter(TextKind.isTeX).map { ($0 as NSString).deletingPathExtension })
            for name in names where !name.hasPrefix(".") && name != "node_modules" && seen < TeXIndex.mostFiles {
                let path = (parent as NSString).appendingPathComponent(name)
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if !project.isFlat { folders.append(path) }
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG else { continue }
                seen += 1
                let file = FileID(path: path), ending = (name as NSString).pathExtension.lowercased()
                // A PDF named like a TeX file beside it is what TeX made of it.
                let isMade = ending == "pdf" && stems.contains((name as NSString).deletingPathExtension)
                if TextKind.isTeX(name) || pictures.contains(ending) && !isMade { named.append(file) }
                if ending == "bib" {
                    named.append(file)
                    bibliographies.append(file)
                }
                if ending == "sty" || ending == "cls" { styles.append(file) }
            }
        }
        return (named, styles, bibliographies)
    }

    private static func path(of file: FileID, from folder: String) -> String {
        let from = folder.split(separator: "/"), to = file.path.split(separator: "/")
        var same = 0
        while same < from.count, same < to.count - 1, from[same] == to[same] { same += 1 }
        return (Array(repeating: "..", count: from.count - same) + to[same...].map(String.init)).joined(separator: "/")
    }

    /// The index as it is filled, and what is in it already.
    private struct Making {
        var index = TeXIndex()
        private var labels: Set<String> = [], cites: Set<String> = [], commands: Set<String> = []
        private var environments: Set<String> = []

        mutating func mark(_ file: FileID, _ line: Int) {
            index.marks.append(.init(file: file, line: line, section: index.sections.indices.last))
        }

        mutating func take(_ item: TeXItem, of file: FileID) {
            switch item.what {
            case .section(let level, let title):
                guard index.sections.count < TeXIndex.mostSections else { return }
                index.sections.append(.init(level: level, title: title, file: file, line: item.line))
                mark(file, item.line)
            case .label(let label):
                if index.labels.count < TeXIndex.mostLabels, labels.insert(label).inserted { index.labels.append(label) }
            case .cite(let cite):
                if index.cites.count < TeXIndex.mostCites, cites.insert(cite.key).inserted { index.cites.append(cite) }
            default: define(item)
            }
        }

        mutating func define(_ item: TeXItem) {
            switch item.what {
            case .command(let name, let body, let provides):
                if index.commands.count < TeXIndex.mostCommands, commands.insert(name).inserted {
                    index.commands.append(name)
                }
                let key = "\\" + name
                guard let body, index.macros[key] != nil ? !provides : index.macros.count < TeXIndex.mostMacros
                else { return }
                index.macros[key] = body
            case .environment(let name):
                if index.environments.count < TeXIndex.mostEnvironments, environments.insert(name).inserted {
                    index.environments.append(name)
                }
            default: break
            }
        }
    }
}
