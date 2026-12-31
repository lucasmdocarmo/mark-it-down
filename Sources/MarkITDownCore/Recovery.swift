import Foundation

public enum RecoveryTiming {
    /// Two seconds after typing stops, and at least every five seconds during steady typing.
    public static func nextWrite(firstUnsaved: Date, lastTyped: Date) -> Date {
        min(lastTyped + 2, firstUnsaved + 5)
    }
}

/// The unsaved text of one document, with all that decides which bytes it is saved as.
public struct RecoveryRecord: Codable, Sendable {
    public let url: URL
    /// `TextBuffer.rawText`: a file that mixes its line endings could not be rebuilt from "\n" alone.
    public let text: String
    public let encoding: FileEncoding
    let marklessEncoding: FileEncoding?
    let guessedWindows1252: Bool
    /// The file the text was typed into, or nil when it was never saved.
    public let stamp: FileStamp?
    public let date: Date
    /// The file this record was read from. Not part of what is saved.
    public internal(set) var name: String?

    private enum CodingKeys: CodingKey { case url, text, encoding, marklessEncoding, guessedWindows1252, stamp, date }

    /// Throws `.codec(.notReversible)` for a buffer that can't be rebuilt from its text. Such a file is read only,
    /// so it has no edits to lose, and its recovered text could be saved over it with bytes missing.
    public init(url: URL, buffer: TextBuffer, stamp: FileStamp?, date: Date) throws {
        guard buffer.isReversible else { throw DocumentError.codec(.notReversible) }
        self.url = url
        text = buffer.rawText
        encoding = buffer.encoding
        marklessEncoding = buffer.marklessEncoding
        guessedWindows1252 = buffer.guessedWindows1252
        self.stamp = stamp
        self.date = date
    }
}

/// Unsaved text on disk, one file per document of this run, and one per record an earlier run left behind.
/// The text is private, so only the owner can read it.
public actor RecoveryStore {
    private let directory: URL
    private var isSetAside = false

    /// One for each run of the app.
    public init(directory: URL) {
        self.directory = directory
    }

    /// Replaces the document's earlier record.
    public func stash(_ record: RecoveryRecord) throws {
        try setAside()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Separately, because a folder that already exists keeps its permissions.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try DocumentFile.replace(file(for: record.url).path, with: JSONEncoder().encode(record), isPrivate: true)
    }

    /// Newest first. Damaged records are left out but stay on disk, where they may still be of use.
    public func pending() -> [RecoveryRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { file in
                var record = try? JSONDecoder().decode(RecoveryRecord.self, from: Data(contentsOf: file))
                record?.name = file.lastPathComponent
                return record
            }
            .sorted { $0.date > $1.date }
    }

    /// What earlier runs left behind, newest first.
    public func leftBehind() -> [RecoveryRecord] {
        // Without names of their own they are still all there is: nothing was written yet.
        do { try setAside() } catch { return pending() }
        return pending().filter { $0.name?.contains("-") ?? false }
    }

    /// Before anything else is written or removed, all an earlier run left behind, damaged records too, gets a name of
    /// its own that `stash` and `clear` never touch. If that fails, the next call tries again.
    private func setAside() throws {
        guard !isSetAside else { return }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return isSetAside = true
        }
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            guard !name.contains("-") else { continue }
            // A rename, so that a crash leaves the record under one of its two names.
            try FileManager.default.moveItem(at: file, to: directory.appending(path: "\(name)-\(UUID().uuidString).json"))
        }
        isSetAside = true
    }

    /// Removes a record that `leftBehind` returned. One that had no name of its own then stays, and is offered again
    /// by the next run: by now this run's record may have that name.
    public func remove(_ record: RecoveryRecord) {
        guard let name = record.name, name.contains("-") else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: name))
    }

    /// Removes the document's record of this run.
    /// A record that can't be removed is only offered once more.
    public func clear(_ url: URL) {
        guard (try? setAside()) != nil else { return }
        try? FileManager.default.removeItem(at: file(for: url))
    }

    private func file(for url: URL) -> URL {
        let name = FileStamp.hash(Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name + ".json")
    }
}
