import Foundation

public struct FileNode: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let isFolder: Bool
    public let isText: Bool
}

public struct ListingOptions: Codable, Equatable, Sendable {
    public var allFiles: Bool
    public var hidden: Bool

    public init(allFiles: Bool = false, hidden: Bool = false) {
        self.allFiles = allFiles
        self.hidden = hidden
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        allFiles = saved.value(.allFiles, or: allFiles)
        hidden = saved.value(.hidden, or: hidden)
    }
}

public enum FolderLister {
    /// Folders first, then in the Finder's order.
    public static func children(of folder: URL, _ options: ListingOptions) throws -> [FileNode] {
        try entries(of: folder.path, hidden: options.hidden).compactMap { entry -> FileNode? in
            let path = folder.path + "/" + entry.name
            let isFolder = entry.isFolder(at: path)
            let isText = entry.info.map { TextKind.isText(path: path, name: entry.name, info: $0) } ?? false
            guard options.allFiles || isFolder || isText else { return nil }
            let url = folder.appending(path: entry.name, directoryHint: isFolder ? .isDirectory : .notDirectory)
            return FileNode(url: url, name: entry.name, isFolder: isFolder, isText: isText)
        }
        .sorted {
            $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    struct Entry {
        let name: String
        /// Of what a link points to. Nil when that cannot be reached.
        let info: stat?
        let isLink: Bool

        /// A package is a folder that the owner sees as one file.
        func isFolder(at path: String) -> Bool {
            guard let info, info.st_mode & S_IFMT == S_IFDIR else { return false }
            var url = URL(filePath: path, directoryHint: .isDirectory)
            if isLink { url.resolveSymlinksInPath() }
            return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
        }
    }

    static func entries(of folder: String, hidden: Bool) throws -> [Entry] {
        guard let directory = opendir(folder) else { throw FileOperationError.system(errno) }
        defer { closedir(directory) }
        var entries: [Entry] = []
        while true {
            errno = 0
            guard let next = readdir(directory) else {
                if errno != 0 { throw FileOperationError.system(errno) }
                return entries
            }
            let name = withUnsafeBytes(of: next.pointee.d_name) {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }
            guard let name, name != ".", name != "..", hidden || name.utf8.first != UInt8(ascii: ".") else {
                continue
            }
            var info = stat()
            var found = fstatat(dirfd(directory), name, &info, AT_SYMLINK_NOFOLLOW) == 0
            // Removed since it was read. Any other failure still leaves an entry to show.
            if !found, errno == ENOENT { continue }
            let isLink = found && info.st_mode & S_IFMT == S_IFLNK
            if isLink { found = fstatat(dirfd(directory), name, &info, 0) == 0 }
            entries.append(Entry(name: name, info: found ? info : nil, isLink: isLink))
        }
    }
}
