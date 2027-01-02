import Darwin
import Foundation
import MarkITDownCore

/// Tectonic's packages. The folder here is the app's alone: no program in a sandbox sees it, so what is in it is
/// what came from the server. Each project compiles with a clone of it, which its document may spoil for itself
/// and for no other project. A clone takes no room until something in it changes.
actor TectonicCache {
    /// The bytes `range` of a file, or all of it, and no more than `limit`.
    typealias Fetch = @Sendable (URL, Range<Int>?, _ limit: Int) async throws -> Data

    enum Failure: Error, Equatable { case noNetwork, badAnswer, tooLarge, notWritable, tooSlow }

    struct Entry: Equatable, Sendable { let offset: Int, length: Int }

    /// Tectonic 0.17.0's own. It is also told to it, so that no configuration file can name another.
    static let bundle = URL(string: "https://relay.fullyjustified.net/default_bundle_v33.tar")!
    /// The same, as Tectonic names the file that holds the bundle's hash.
    static let key = "https,58,,47,,47,relay.fullyjustified.net,47,default_bundle_v33.tar"

    private let folder: URL, names: [String]?, fetch: Fetch, limit: Int, seconds: Double
    /// The one download that runs, and all who wait for it.
    private var waiting: [UUID: (progress: @Sendable (Int, Int) -> Void, end: CheckedContinuation<Void, any Error>)] = [:]
    private var download: (number: Int, task: Task<Void, Never>)?
    private var downloads = 0
    /// Set when the disk the clones are on can't make one.
    private(set) var cannotClone = false
    private var loaded: (hash: String, entries: [String: Entry])?

    /// `names` is what `prepare` brings in: without it, the list in the app. It has `seconds` for all of it.
    init(folder: URL, names: [String]? = nil, limit: Int = 1 << 30, seconds: Double = 600,
         fetch: @escaping Fetch = TectonicCache.download) {
        self.folder = folder
        self.names = names
        self.limit = limit
        self.seconds = seconds
        self.fetch = fetch
    }

    private var base: [String] {
        if let names { return names }
        guard let url = Bundle.main.url(forResource: "tectonic-base", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    var isReady: Bool {
        guard let (hash, entries) = load(), !base.isEmpty else { return false }
        return base.allSatisfy { name in entries[name].map { isThere(name, $0, hash) } ?? true }
    }

    /// Whether the bundle holds a file of this name, or a font that is asked for without its ending. A package is
    /// always asked for with it: a picture `photo` is not `photo.sty`.
    func has(_ name: String) -> Bool {
        guard let entries = load()?.entries else { return false }
        return ["", ".tfm", ".otf"].contains { entries[name + $0] != nil }
    }

    /// One byte of the bundle. A network that swallows what is sent gets `seconds`, not the request's own 30.
    func isOnline(seconds: Double = 5) async -> Bool {
        let fetch = fetch
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await fetch(Self.bundle, 0..<1, 1)) != nil }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// The index and the base files, eight at a time. What is there stays, so a next call goes on from it. Calls
    /// at the same time share one download, which ends when the last of them has given up.
    func prepare(progress: @escaping @Sendable (Int, Int) -> Void) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (end: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { return end.resume(throwing: Failure.noNetwork) }
                waiting[id] = (progress, end)
                guard download == nil else { return }
                downloads += 1
                let number = downloads
                download = (number, Task { await self.run(number) })
            }
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func leave(_ id: UUID) {
        waiting.removeValue(forKey: id)?.end.resume(throwing: Failure.noNetwork)
        guard waiting.isEmpty else { return }
        download?.task.cancel()
        download = nil
    }

    private func run(_ number: Int) async {
        let result: Result<Void, any Error>
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.bring() }
                group.addTask { [seconds] in
                    try await Task.sleep(for: .seconds(seconds))
                    throw Failure.tooSlow
                }
                defer { group.cancelAll() }
                try await group.next()
            }
            result = .success(())
        } catch {
            result = .failure(error as? Failure ?? .noNetwork)
        }
        // One that everybody left says nothing to those who wait for the next.
        guard download?.number == number else { return }
        download = nil
        let ended = waiting.values
        waiting = [:]
        for user in ended { user.end.resume(with: result) }
    }

    private func tell(_ done: Int, _ total: Int) {
        for user in waiting.values { user.progress(done, total) }
    }

    private func bring() async throws {
        do {
            let (hash, entries) = if let found = load() { found } else { try await index() }
            let data = folder.appending(path: "bundles/data/\(hash)", directoryHint: .isDirectory)
            try makeFolder(data)
            let wanted = base.compactMap { name in entries[name].map { (name, $0) } }
                .filter { !isThere($0.0, $0.1, hash) }
            let used = ((try? FileManager.default.contentsOfDirectory(at: data, includingPropertiesForKeys: [.fileSizeKey]))
                ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            guard wanted.reduce(used, { $0 + $1.1.length }) <= limit else { throw Failure.tooLarge }
            tell(0, wanted.count)
            let fetch = fetch
            try await withThrowingTaskGroup(of: (String, Data).self) { group in
                var waiting = wanted.makeIterator(), done = 0
                func add() {
                    guard let (name, entry) = waiting.next() else { return }
                    group.addTask { (name, try await Self.bytes(of: entry, with: fetch)) }
                }
                for _ in 0..<8 { add() }
                while let (name, bytes) = try await group.next() {
                    // Written beside its place and moved there, and only at its full length.
                    try write(bytes, to: data.appending(path: name, directoryHint: .notDirectory))
                    done += 1
                    tell(done, wanted.count)
                    add()
                }
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.noNetwork
        }
    }

    private func index() async throws -> (hash: String, entries: [String: Entry]) {
        let packed = try await fetch(URL(string: Self.bundle.absoluteString + ".index.gz")!, nil, 32 << 20)
        guard let text = Gzip.inflate(packed, limit: 64 << 20) else { throw Failure.badAnswer }
        let entries = Self.entries(in: text)
        guard let sum = entries["SHA256SUM"], sum.length == 64 else { throw Failure.badAnswer }
        let hash = String(decoding: try await Self.bytes(of: sum, with: fetch), as: UTF8.self)
        // It becomes the name of a folder.
        guard Self.isHash(hash) else { throw Failure.badAnswer }
        let bundles = folder.appending(path: "bundles", directoryHint: .isDirectory)
        try makeFolder(bundles.appending(path: "data"))
        try makeFolder(bundles.appending(path: "hashes"))
        try write(text, to: bundles.appending(path: "data/\(hash).index"))
        try write(Data((hash + "\n").utf8), to: bundles.appending(path: "hashes/" + Self.key))
        loaded = (hash, entries)
        return (hash, entries)
    }

    private func load() -> (hash: String, entries: [String: Entry])? {
        if let loaded { return loaded }
        let bundles = folder.appending(path: "bundles")
        guard let named = try? String(contentsOf: bundles.appending(path: "hashes/" + Self.key), encoding: .utf8)
        else { return nil }
        let hash = named.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isHash(hash), let text = try? Data(contentsOf: bundles.appending(path: "data/\(hash).index"))
        else { return nil }
        // One that reads as empty or damaged is fetched again.
        let entries = Self.entries(in: text)
        guard entries["SHA256SUM"] != nil else { return nil }
        loaded = (hash, entries)
        return loaded
    }

    private func isThere(_ name: String, _ entry: Entry, _ hash: String) -> Bool {
        var info = stat()
        return lstat(folder.path + "/bundles/data/\(hash)/\(name)", &info) == 0 && info.st_size == entry.length
    }

    private func makeFolder(_ url: URL) throws {
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        catch { throw Failure.notWritable }
    }

    private func write(_ data: Data, to url: URL) throws {
        do { try data.write(to: url, options: .atomic) } catch { throw Failure.notWritable }
    }

    private static func isHash(_ text: String) -> Bool {
        text.utf8.count == 64 && text.allSatisfy(\.isHexDigit)
    }

    /// A name that stays in its folder and hides in none.
    static func accepts(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 200 && name.first != "." && !name.contains("/")
            && !name.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
    }

    /// The lines `name offset length`; any other, and any name that `accepts` refuses, is left out.
    static func entries(in index: Data) -> [String: Entry] {
        var found: [String: Entry] = [:]
        for line in String(decoding: index, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count == 3, let offset = Int(words[1]), let length = Int(words[2]), offset >= 0,
                  offset < 1 << 40, length >= 0, length <= 256 << 20, accepts(String(words[0])) else { continue }
            found[String(words[0])] = Entry(offset: offset, length: length)
        }
        return found
    }

    private static func bytes(of entry: Entry, with fetch: Fetch) async throws -> Data {
        guard entry.length > 0 else { return Data() }
        let data = try await fetch(bundle, entry.offset..<(entry.offset + entry.length), entry.length)
        guard data.count == entry.length else { throw Failure.badAnswer }
        return data
    }

    // MARK: - A project's clone

    /// Brings `clone`, a folder of one project's, up to what is here. What it already has stays: a document may
    /// have written it, so nothing is written through it, and no link in it is followed.
    func clone(into clone: URL) -> Bool {
        guard let (hash, _) = load() else { return false }
        for part in ["", "bundles", "bundles/data", "bundles/data/\(hash)", "bundles/hashes"] {
            guard TeXCompiler.makeFolder(clone.appending(path: part, directoryHint: .isDirectory)) else { return false }
        }
        func take(_ names: [String], in part: String) -> Bool {
            let target = open(clone.path + "/" + part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard target >= 0 else { return false }
            defer { close(target) }
            for name in names {
                // `clonefileat` follows a link that leads nowhere and makes a file there, so any name that is
                // taken is left alone. Nothing else runs in the clone meanwhile.
                var info = stat()
                if fstatat(target, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { continue }
                if clonefileat(AT_FDCWD, folder.path + "/" + part + "/" + name, target, name, 0) != 0, errno != EEXIST {
                    cannotClone = errno == ENOTSUP || errno == EXDEV
                    return false
                }
            }
            return true
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/bundles/data/\(hash)")) ?? []
        return take([Self.key], in: "bundles/hashes") && take([hash + ".index"], in: "bundles/data")
            && take(files.filter(Self.accepts), in: "bundles/data/\(hash)")
    }

    /// After a run that did not end well, a clone may hold a file that is cut off. Every package that is not as
    /// long as the list says goes, and the formats, which Tectonic makes again.
    func repair(_ clone: URL) {
        guard let (hash, entries) = load() else { return }
        for (part, isWhole) in [("bundles/data/\(hash)", true), ("formats", false)] {
            let parent = open(clone.path + "/" + part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { continue }
            defer { close(parent) }
            for name in (try? FileManager.default.contentsOfDirectory(atPath: clone.path + "/" + part)) ?? [] {
                var info = stat()
                if isWhole, fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                   entries[name]?.length == Int(info.st_size) { continue }
                unlinkat(parent, name, 0)
            }
        }
    }

    // MARK: - The network

    /// HTTPS, to the bundle's own domain: its server sends every request on to another of its hosts.
    static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.port ?? 443 == 443, let host = url.host()?.lowercased()
        else { return false }
        return host.hasSuffix(".fullyjustified.net")
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map(TectonicCache.allows) == true ? request : nil
        }
    }

    private static let session = URLSession(configuration: .ephemeral)

    static func download(_ url: URL, _ range: Range<Int>?, _ limit: Int) async throws -> Data {
        guard allows(url) else { throw Failure.badAnswer }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        let (stream, response) = try await session.bytes(for: request, delegate: Redirects())
        // A server that sends the whole bundle in place of a part of it is not read.
        guard let response = response as? HTTPURLResponse, response.statusCode == (range == nil ? 200 : 206),
              response.url.map(allows) == true, response.expectedContentLength <= limit else {
            stream.task.cancel()
            throw Failure.badAnswer
        }
        var found: [UInt8] = []
        found.reserveCapacity(max(Int(response.expectedContentLength), 0))
        for try await byte in stream {
            guard found.count < limit else {
                stream.task.cancel()
                throw Failure.badAnswer
            }
            found.append(byte)
        }
        return Data(found)
    }
}
