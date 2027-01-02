import Foundation

/// Which file or folder something refers to: its absolute path with links resolved, in the disk's own spelling.
public struct FileID: Hashable, Codable, Sendable {
    public let path: String

    /// Never equal to the ID of a file, whose path starts with "/".
    private static let notAFile = "url:"

    /// The only place that builds one from a location.
    /// Of an item that does not exist, the deepest parent that does is resolved and the rest is kept as given.
    /// A URL that names no file stands for itself.
    public init(_ url: URL) {
        guard url.isFileURL else {
            path = Self.notAFile + url.absoluteString
            return
        }
        var full = url.absoluteURL.path
        if !full.hasPrefix("/") {
            full = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(full)
            // There is no current folder once it is removed.
            if !full.hasPrefix("/") { full = "/" + full }
        }
        path = Self.withoutDownloading { Self.resolve(full) }
    }

    init(path: String) {
        self.path = path
    }

    /// Takes a saved path as it is, without asking the disk, but for trailing slashes. Nil when `init` could not
    /// have made it.
    init?(saved: String) {
        guard saved.hasPrefix("/") || saved.hasPrefix(Self.notAFile) else { return nil }
        var saved = saved[...]
        while saved.hasPrefix("/"), saved.count > 1, saved.hasSuffix("/") { saved = saved.dropLast() }
        path = String(saved)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = FileID(saved: try container.decode(String.self, forKey: .path)) else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: container, debugDescription: "Not a full path")
        }
        self = id
    }

    /// `path` must be absolute.
    private static func resolve(_ path: String) -> String {
        var found = path, missing: [String] = []
        var resolved = diskPath(found)
        while resolved == nil, found != "/" {
            missing.append((found as NSString).lastPathComponent)
            found = (found as NSString).deletingLastPathComponent
            resolved = diskPath(found)
        }
        // Nothing below the missing part can be a link, so "." and ".." there mean what they say.
        let whole = missing.reversed().reduce(resolved ?? found) { path, name in
            switch name {
            case ".": path
            case "..": (path as NSString).deletingLastPathComponent
            default: (path as NSString).appendingPathComponent(name)
            }
        }
        // But ".." can lead back to what exists, links and all. The second time there is none left.
        return missing.contains("..") ? resolve(whole) : whole
    }

    /// Of a URL that named no file, that URL again.
    public var url: URL {
        if path.hasPrefix(Self.notAFile), let url = URL(string: String(path.dropFirst(Self.notAFile.count))) {
            return url
        }
        return URL(filePath: path, directoryHint: .notDirectory)
    }

    /// This ID after `old` was renamed or moved to `new`; itself when it is neither `old` nor below it.
    public func following(_ old: FileID, to new: FileID) -> FileID {
        if self == old { return new }
        guard isBelow(old) else { return self }
        let rest = path.split(separator: "/").dropFirst(old.path.split(separator: "/").count)
        return FileID(path: (new.path as NSString).appendingPathComponent(rest.joined(separator: "/")))
    }

    /// Whether this is inside `folder`, going by whole names: "/ab" is not inside "/a".
    public func isBelow(_ folder: FileID) -> Bool {
        guard path.hasPrefix("/"), folder.path.hasPrefix("/") else { return false }
        let own = path.split(separator: "/"), outer = folder.path.split(separator: "/")
        return own.count > outer.count && own.starts(with: outer)
    }

    /// Unlike `realpath`, this gives the disk's letter case and the usual name of what the data volume holds,
    /// and it opens nothing. Nil when there is nothing there.
    private static func diskPath(_ path: String) -> String? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(bitPattern: ATTR_CMN_FULLPATH)
        // The answer: its length, where the path starts and how long it is, then the path.
        var answer = [UInt8](repeating: 0, count: 12 + 4 * Int(PATH_MAX))
        guard getattrlist(path, &wanted, &answer, answer.count, 0) == 0 else { return nil }
        return answer.withUnsafeBytes { bytes in
            let start = 4 + Int(bytes.loadUnaligned(fromByteOffset: 4, as: Int32.self))
            return String(validatingCString: bytes.baseAddress!.advanced(by: start).assumingMemoryBound(to: CChar.self))
        }
    }

    /// A folder that is only in the cloud is treated as missing rather than fetched, which could take forever.
    static func withoutDownloading<T>(_ body: () throws -> T) rethrows -> T {
        let before = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, before) }
        return try body()
    }
}
