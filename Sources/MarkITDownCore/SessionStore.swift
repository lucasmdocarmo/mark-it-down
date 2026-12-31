import Foundation
import Synchronization

/// The session on disk. It names the owner's folders and files, so only the owner can read it.
public struct SessionStore: Sendable {
    private let directory: URL
    /// Shared by the copies of this store.
    private let memory = Memory()
    private var file: URL { directory.appending(path: "session.json") }

    private static let version = 1

    public init(directory: URL) {
        self.directory = directory
    }

    /// An empty session when there is none, or none can be had. A file that is not wholly understood is first
    /// copied to `session.damaged.json`, or `-2` to `-5`; one that gives no session at all is moved there.
    /// One that cannot be read stays where it is.
    public func load() -> AppSession {
        // Held throughout: a file saved meanwhile must not be taken for the damaged one and removed.
        memory.known.withLock { known in
            guard let data = try? Data(contentsOf: file) else { return AppSession() }
            let (session, isWhole) = Self.decode(data)
            if isWhole {
                known = data
            } else if keepCopy(of: data), session == nil {
                // Where no copy can be made the file stays, and `save` sees to it.
                try? FileManager.default.removeItem(at: file)
            }
            return session ?? AppSession()
        }
    }

    /// A file that holds anything but what this store last loaded whole or saved is copied first, as `load` does.
    /// Throws, leaving the file alone, if that fails or the file cannot be read. Writes nothing when the file
    /// already holds this session.
    public func save(_ session: AppSession) throws {
        try memory.known.withLock { known in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Separately, because a folder that already exists keeps its permissions.
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let encoder = JSONEncoder()
            // The same session must give the same bytes.
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(Saved(session: session))
            do {
                let old = try Data(contentsOf: file)
                if old != known {
                    guard keepCopy(of: old) else {
                        throw DocumentError.writeFailed("No copy of the earlier session could be kept.")
                    }
                } else if old == data {
                    return
                }
            } catch CocoaError.fileReadNoSuchFile {}
            try DocumentFile.replace(file.path, with: data, isPrivate: true)
            known = data
        }
    }

    private static func decode(_ data: Data) -> (session: AppSession?, isWhole: Bool) {
        let losses = DecodingLosses()
        let session = DecodingLosses.$current.withValue(losses) { () -> AppSession? in
            let decoder = JSONDecoder()
            // A newer version may mean something else by the same names.
            guard let header = try? decoder.decode(Header.self, from: data), header.version <= version else {
                return nil
            }
            return try? decoder.decode(AppSession.self, from: data)
        }
        return (session, session != nil && !losses.happened)
    }

    /// Whether these bytes are now kept under one of the names for copies. When all are taken, the last is replaced.
    private func keepCopy(of data: Data) -> Bool {
        let names = (1...5).map { directory.appending(path: "session.damaged\($0 == 1 ? "" : "-\($0)").json") }
        if names.contains(where: { (try? Data(contentsOf: $0)) == data }) { return true }
        var info = stat()
        let free = names.first { lstat($0.path, &info) != 0 && errno == ENOENT }
        return (try? DocumentFile.replace((free ?? names[4]).path, with: data, isPrivate: true)) != nil
    }

    /// The bytes of the last session loaded whole or saved.
    private final class Memory: Sendable {
        let known = Mutex<Data?>(nil)
    }

    private struct Header: Codable {
        let version: Int

        init(version: Int) {
            self.version = version
        }

        init(from decoder: Decoder) throws {
            version = try decoder.container(keyedBy: CodingKeys.self).value(.version, or: 1)
        }
    }

    private struct Saved: Encodable {
        let session: AppSession

        func encode(to encoder: Encoder) throws {
            try Header(version: SessionStore.version).encode(to: encoder)
            try session.encode(to: encoder)
        }
    }
}

// MARK: - Lenient decoding

/// Notes that something saved was left out or replaced because it could not be understood.
private final class DecodingLosses: @unchecked Sendable {
    /// Of the decoding under way, which is all on one thread.
    @TaskLocal static var current: DecodingLosses?
    var happened = false
}

extension KeyedDecodingContainer {
    /// The saved value, or `fallback` when it is missing or cannot be understood.
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        do {
            return try decodeIfPresent(T.self, forKey: key) ?? fallback
        } catch {
            DecodingLosses.current?.happened = true
            return fallback
        }
    }

    /// The saved list without the entries that cannot be understood.
    func list<T: Decodable>(_ key: Key) -> [T] {
        value(key, or: [Lossy<T>]()).compactMap(\.value)
    }
}

private struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) {
        do {
            value = try T(from: decoder)
        } catch {
            DecodingLosses.current?.happened = true
            value = nil
        }
    }
}
