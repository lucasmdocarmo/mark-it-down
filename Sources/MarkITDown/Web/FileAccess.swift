import Foundation
import MarkITDownCore
import Synchronization

/// Decides which files a document may show: those in the open folder, those in the document's own folder, and those
/// the owner has allowed one by one.
struct FileAccess: Sendable {
    enum Decision: Equatable {
        case allow(URL)
        /// The file the owner is asked about, with links resolved: the one that would be shown.
        case ask(URL)
        case missing
        /// It is there, but can't be read now: no permission, too many open files, a disk that doesn't answer.
        case failed
    }

    enum Found {
        case allowed(ServedFile)
        /// Not opened: that alone can make macOS ask for the owner's permission.
        case mustAsk(URL)
        case missing
        case failed
    }

    private var allowed: Set<String> = []

    /// `file` is exactly the one from `Decision.ask`. It is known by its place, so it stays allowed when it is edited.
    /// Links are not resolved again: whatever has come to its place since then was not asked about.
    mutating func allow(_ file: URL) {
        allowed.insert(file.path)
    }

    /// `request` is `mid-file://<document id>/<path as written in the document>`. `folder` is nil when none is open.
    func resolve(_ request: URL, folder: URL?, document: URL) -> Decision {
        Self.path(in: request).map { resolve(path: $0, folder: folder, document: document) } ?? .missing
    }

    /// `path` is as written in the document.
    func resolve(path: String, folder: URL?, document: URL) -> Decision {
        switch open(path: path, folder: folder, document: document) {
        case .allowed(let file): .allow(file.url)
        case .mustAsk(let file): .ask(file)
        case .missing: .missing
        case .failed: .failed
        }
    }

    /// Like `resolve`, but hands over the very file that was checked, so that nothing can be put in its place.
    /// This waits for the disk.
    func open(_ request: URL, folder: URL?, document: URL) -> Found {
        Self.path(in: request).map { open(path: $0, folder: folder, document: document) } ?? .missing
    }

    private func open(path: String, folder: URL?, document: URL) -> Found {
        let (home, folders) = Self.folders(folder: folder, document: document)
        func isAllowed(_ path: String) -> Bool {
            allowed.contains(path) || folders.contains { Self.isPath(path, below: $0) }
        }
        for name in Self.names(for: path) {
            guard let full = Self.fullPath(name, from: home) else { continue }
            let place = FileID(URL(filePath: full))
            do {
                guard try ServedFile.isFile(place.path) else { continue }
                guard isAllowed(place.path) else { return .mustAsk(place.url) }
                let file = try ServedFile(place.path)
                // Something else may have come to that place in between.
                return isAllowed(file.path) ? .allowed(file) : .mustAsk(file.url)
            } catch {
                if error.isMissing { continue }
                return .failed
            }
        }
        return .missing
    }

    /// Where a link with this path leads, files and folders alike. Nothing is opened, but this waits for the disk.
    /// `fragment` is what follows the "#", unless that is part of the file's name. Nil when nothing is there.
    static func find(_ path: String, folder: URL?, document: URL) -> (place: URL, isInside: Bool, fragment: String?)? {
        let (home, folders) = folders(folder: folder, document: document)
        for name in names(for: path) {
            guard let full = fullPath(name, from: home) else { continue }
            let place = FileID(URL(filePath: full))
            guard FileManager.default.fileExists(atPath: place.path) else { continue }
            let isInside = folders.contains { $0 == place.path || isPath(place.path, below: $0) }
            let mark = path.firstIndex(of: "#").flatMap { ![path, unescaped(path)].contains(name) ? $0 : nil }
            return (place.url, isInside, mark.map { String(path[path.index(after: $0)...]) })
        }
        return nil
    }

    /// `home` is the document's own folder, where its paths start.
    private static func folders(folder: URL?, document: URL) -> (home: String?, all: [String]) {
        let home = realPath(document).map { ($0 as NSString).deletingLastPathComponent }
        return (home, [folder.flatMap(realPath), home].compactMap { $0 })
    }

    /// Nil in an unsaved document, which has no folder for a path to start from.
    private static func fullPath(_ name: String, from home: String?) -> String? {
        name.hasPrefix("/") ? name : home.map { $0 + "/" + name }
    }

    /// Nil for an address that names no place on the disk. An empty or partial path would count from the app's current
    /// folder, which is often "/": then everything would be allowed.
    private static func realPath(_ url: URL) -> String? {
        url.isFileURL && url.relativePath.hasPrefix("/") ? FileID(url).path : nil
    }

    /// By whole names: "/ab/c" is not below "/a". Nothing is below a folder without a full path.
    private static func isPath(_ path: String, below folder: String) -> Bool {
        folder.hasPrefix("/") && path.utf8.starts(with: (folder.hasSuffix("/") ? folder : folder + "/").utf8)
    }

    /// The document's id in a request.
    static func document(in request: URL) -> String? { parts(of: request)?.id }

    // MARK: - Names

    private static func parts(of request: URL) -> (id: String, rest: String)? {
        // Cut by hand: `URL` would take a "#" or "?" in a name for the end of the path.
        let whole = request.absoluteString, scheme = "mid-file://"
        guard whole.lowercased().hasPrefix(scheme) else { return nil }
        let parts = whole.dropFirst(scheme.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        // After the id may follow which state of the file is meant. It only makes the address another one.
        return (String(parts[0].prefix { $0 != "," }), String(parts[1]))
    }

    private static func path(in request: URL) -> String? { parts(of: request).map { unescaped($0.rest) } }

    /// What a path can mean, the likeliest first. In a document `a%20b.png` normally stands for "a b.png" and
    /// `a.svg#part` for "a.svg", but files with just those names exist too.
    private static func names(for written: String) -> [String] {
        let withoutSuffix = String(written.prefix { $0 != "#" && $0 != "?" })
        return [unescaped(written), written, unescaped(withoutSuffix)].filter { !$0.isEmpty && !$0.contains("\0") }
    }

    /// Leaves a "%" that starts no escape as it is, and all of the text if the result would not be text.
    private static func unescaped(_ text: String) -> String {
        var bytes: [UInt8] = [], rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "%"), let high = rest.first.flatMap(hexValue),
               let low = rest.dropFirst().first.flatMap(hexValue) {
                bytes.append(high << 4 | low)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte)
            }
        }
        return String(validating: bytes, as: UTF8.self) ?? text
    }

    private static func hexValue(_ digit: UInt8) -> UInt8? {
        Character(UnicodeScalar(digit)).hexDigitValue.map(UInt8.init)
    }
}

/// Why a file could not be opened: the system's error code.
struct FileFailure: Error {
    let code: Int32

    /// Anything else, such as too many open files, says nothing about whether the file is there.
    var isMissing: Bool { [ENOENT, ENOTDIR, ELOOP, ENAMETOOLONG].contains(code) }
}

/// A regular file, open for reading until `close`, or until the last reference to it is gone.
final class ServedFile: Sendable {
    /// With links resolved.
    let path: String
    let size: Int
    /// Another one once the file is written again or replaced.
    let stamp: String
    /// Nil once closed. The lock keeps a read from using a descriptor that has been closed and given to another file.
    private let descriptor: Mutex<Int32?>

    var url: URL { URL(filePath: path, directoryHint: .notDirectory) }

    /// False for a folder, a device or a pipe. Merely opening a device can set it off, so ask this first.
    fileprivate static func isFile(_ path: String) throws(FileFailure) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { throw FileFailure(code: errno) }
        return info.st_mode & S_IFMT == S_IFREG
    }

    fileprivate init(_ path: String) throws(FileFailure) {
        // Something else may be there by now. Without O_NONBLOCK, a pipe would wait for a writer.
        let file = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard file >= 0 else { throw FileFailure(code: errno) }
        var info = stat(), real = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fstat(file, &info) == 0, fcntl(file, F_GETPATH, &real) == 0 else {
            let code = errno
            Darwin.close(file)
            throw FileFailure(code: code)
        }
        let name = real.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) }
        guard info.st_mode & S_IFMT == S_IFREG, let name else {
            Darwin.close(file)
            throw FileFailure(code: ENOENT)
        }
        // A file still in the cloud is fetched while reading, which has to wait.
        _ = fcntl(file, F_SETFL, fcntl(file, F_GETFL) & ~O_NONBLOCK)
        self.path = name
        size = Int(info.st_size)
        stamp = "\(info.st_ino)-\(info.st_mtimespec.tv_sec)-\(info.st_mtimespec.tv_nsec)-\(info.st_size)"
        descriptor = Mutex(file)
    }

    deinit {
        close()
    }

    func close() {
        descriptor.withLock {
            if let file = $0 { Darwin.close(file) }
            $0 = nil
        }
    }

    /// Fewer bytes than asked for only at the end of the file; nil when it can't be read.
    func read(_ range: Range<Int>) -> Data? {
        descriptor.withLock { file in
            guard let file else { return nil }
            var data = Data(count: range.count), done = 0
            while done < range.count {
                let count = data.withUnsafeMutableBytes {
                    pread(file, $0.baseAddress! + done, range.count - done, off_t(range.lowerBound + done))
                }
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return nil }
                if count == 0 { break }
                done += count
            }
            return data.prefix(done)
        }
    }
}
