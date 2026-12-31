import Foundation

/// Finds the text files of a folder by name.
public actor NameSearch {
    private let root: URL
    private var files: [File] = []
    private var started = 0, applied = 0

    public init(root: URL) {
        self.root = root
    }

    /// Reads the folder again. Until that is done, and if it is cancelled, `find` uses the earlier list.
    public func refresh() async {
        started += 1
        let number = started
        guard let found = try? await Self.scan(root), number > applied else { return }
        files = found
        applied = number
    }

    public func find(_ query: String, limit: Int = 50) -> [URL] {
        let query = Folded(query.trimmingCharacters(in: .whitespacesAndNewlines)).scalars
        guard !query.isEmpty else { return [] }
        let matches = files.indices.compactMap { index in
            files[index].rank(query).map { (rank: $0, length: files[index].nameLength, index: index) }
        }
        // The files are in path order, so the index settles what rank and length leave equal.
        return matches.sorted { ($0.rank, $0.length, $0.index) < ($1.rank, $1.length, $1.index) }
            .prefix(max(limit, 0)).map { files[$0.index].url }
    }

    /// Text without case and accents, one spelling for each letter, and where its words start.
    struct Folded {
        var scalars: [Unicode.Scalar] = []
        var wordStarts: [Bool] = []

        init(_ text: String) {
            scalars.reserveCapacity(text.utf8.count)
            wordStarts.reserveCapacity(text.utf8.count)
            var previous: Character = " "
            for character in text {
                var start = (character.isLetter || character.isNumber)
                    && (!(previous.isLetter || previous.isNumber) || previous.isLowercase && character.isUppercase)
                previous = character
                // Most names are ASCII, which needs none of Foundation's slow folding.
                let plain = character.isASCII
                    ? String(character).lowercased()
                    : String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .precomposedStringWithCanonicalMapping
                for scalar in plain.unicodeScalars {
                    scalars.append(scalar)
                    wordStarts.append(start)
                    start = false
                }
            }
        }
    }

    private struct File: Sendable {
        let url: URL
        /// The path below the root; the name is its end.
        let path: [Unicode.Scalar]
        let wordStarts: [Bool]
        let nameStart: Int

        var nameLength: Int { path.count - nameStart }

        init(url: URL, relativePath: String) {
            let folded = Folded(relativePath)
            self.url = url
            path = folded.scalars
            wordStarts = folded.wordStarts
            nameStart = path.lastIndex(of: "/").map { $0 + 1 } ?? 0
        }

        /// Lower is better: a run that starts the name, starts of words, letters anywhere in the name, the path.
        func rank(_ query: [Unicode.Scalar]) -> Int? {
            let name = path[nameStart...]
            if name.starts(with: query) { return 0 }
            if Self.isSpread(query, in: name) {
                return startsWords(query) ? 1 : 2
            }
            return Self.isSpread(query, in: path[...]) ? 3 : nil
        }

        private static func isSpread(_ query: [Unicode.Scalar], in text: ArraySlice<Unicode.Scalar>) -> Bool {
            var next = 0
            for scalar in text where scalar == query[next] {
                next += 1
                if next == query.count { return true }
            }
            return false
        }

        /// Whether each letter can start a word of the name or follow on from the letter before it.
        private func startsWords(_ query: [Unicode.Scalar]) -> Bool {
            var ends = (nameStart..<path.count).filter { wordStarts[$0] && path[$0] == query[0] }
            for letter in query.dropFirst() {
                guard let first = ends.first else { return false }
                var next: [Int] = [], before = 0
                for index in (first + 1)..<max(path.count, first + 1) where path[index] == letter {
                    while before < ends.count, ends[before] < index - 1 { before += 1 }
                    let follows = before < ends.count && ends[before] == index - 1
                    if follows || wordStarts[index] { next.append(index) }
                }
                ends = next
            }
            return !ends.isEmpty
        }
    }

    private struct Folder {
        let url: URL
        let relativePath: String
    }

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Whether what a link leads to would be passed over where it is. Below the open folder every part of its path
    /// counts; outside it, only its own name.
    private static func isSkippedTarget(of link: String, isDirectory: Bool, root: String) -> Bool {
        let target = resolved(link)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let isBelow = target.hasPrefix(prefix)
        let parts = isBelow
            ? target.dropFirst(prefix.count).split(separator: "/").map(String.init)
            : [(target as NSString).lastPathComponent]
        var path = root
        for (index, name) in parts.enumerated() {
            path += "/" + name
            // `.git` is hidden like any other dot name.
            if name.hasPrefix(".") { return true }
            guard index < parts.count - 1 || isDirectory else { continue }
            if name == "node_modules" { return true }
            var info = stat()
            // A package, which the search does not go into.
            if isBelow, stat(path, &info) == 0,
               !FolderLister.Entry(name: name, info: info, isLink: false).isFolder(at: path) {
                return true
            }
        }
        return false
    }

    /// Not on the actor, so that `find` keeps answering meanwhile.
    private static func scan(_ root: URL) async throws -> [File] {
        var found: [(file: URL, relativePath: String)] = []
        var visited: Set<Identity> = []
        let realRoot = resolved(root.path)
        // A link to one of these would lead the search far outside the open folder.
        let around = Set(FileOperations.selfAndAncestors(of: root.path).map { Identity($0) })
        // Links wait until the real folders are done, so that a file is listed under its own path.
        var folders = [Folder(url: root, relativePath: "")], links: [Folder] = []
        var nextFolder = 0, nextLink = 0
        while nextFolder < folders.count || nextLink < links.count {
            try Task.checkCancellation()
            let folder: Folder
            if nextFolder < folders.count {
                folder = folders[nextFolder]
                nextFolder += 1
            } else {
                folder = links[nextLink]
                nextLink += 1
            }
            var info = stat()
            guard stat(folder.url.path, &info) == 0, visited.insert(Identity(info)).inserted,
                  let entries = try? FolderLister.entries(of: folder.url.path, hidden: false)
            else { continue }
            for entry in entries.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                try Task.checkCancellation()
                guard let info = entry.info else { continue }
                let path = folder.url.path + "/" + entry.name
                let relativePath = folder.relativePath + entry.name
                let isDirectory = info.st_mode & S_IFMT == S_IFDIR
                if entry.isLink, isSkippedTarget(of: path, isDirectory: isDirectory, root: realRoot) { continue }
                if isDirectory {
                    guard entry.name != "node_modules", entry.isFolder(at: path),
                          !(entry.isLink && around.contains(Identity(info)))
                    else { continue }
                    let inner = Folder(url: folder.url.appending(path: entry.name, directoryHint: .isDirectory),
                                       relativePath: relativePath + "/")
                    if entry.isLink { links.append(inner) } else { folders.append(inner) }
                } else if TextKind.isText(path: path, name: entry.name, info: info) {
                    let url = folder.url.appending(path: entry.name, directoryHint: .notDirectory)
                    found.append((url, relativePath))
                }
            }
        }
        found.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        try Task.checkCancellation()
        return found.map { File(url: $0.file, relativePath: $0.relativePath) }
    }
}
