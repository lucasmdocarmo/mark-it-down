import Foundation
import WebKit

/// Serves pictures, video and sound from the disk to the page, as far as `FileAccess` allows.
///
/// A request is `mid-file://<document id>/<path as written in the document>`. The page has to build it with
/// `encodeURIComponent(path)`: anything less, and the browser removes the "../" at the start of a path.
/// Answers without a file: 403 when the owner has to be asked, 404 when it is missing, 415 when it is of another kind,
/// 503 when it can't be read now. The page asks with HEAD first, because an `<img>` doesn't tell it which it was.
final class FileSchemeHandler: NSObject, WKURLSchemeHandler {
    /// `folder` is nil when none is open.
    typealias Place = (document: URL, folder: URL?)

    private static let pieceSize = 256 * 1024

    private let locate: (String) -> Place?
    private var access = FileAccess()
    /// Those WebKit still wants an answer to, and those of them whose turn has not come.
    private var requests: [ObjectIdentifier: Request] = [:]
    private var waiting: [Request] = []
    /// The system lets an app open 256 files, and saving needs some too. Each request also takes a thread while it
    /// waits for the disk. One that was stopped gives up its place only when the disk has answered, so 24 of them stuck
    /// on a dead network disk stop the media of this window until it does. A paused video keeps no place: the part it
    /// asked for is sent at once, and WebKit holds it.
    private var freePlaces = 24
    // Reading can wait long for a slow disk, which must not hold up others.
    private let queue = DispatchQueue(label: "MarkITDown.FileSchemeHandler", qos: .userInitiated, attributes: .concurrent)

    /// `locate` gives the place of the document with an id, or nil when there is none. The handler lives as long as
    /// the web view, so the closure must not keep the web view or its owner.
    init(locate: @escaping (String) -> Place?) {
        self.locate = locate
    }

    /// Allows one file until the app quits: the one from `FileAccess.Decision.ask`.
    func allow(_ file: URL) {
        access.allow(file)
    }

    /// What stands in the way of showing `path`, as it is written in the document.
    func resolve(_ path: String, folder: URL?, document: URL) async -> FileAccess.Decision {
        await onQueue { [access] in access.resolve(path: path, folder: folder, document: document) }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) { start(task) }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stop(task) }

    func start(_ task: any WKURLSchemeTask) {
        let request = Request(task)
        requests[ObjectIdentifier(task)] = request
        waiting.append(request)
        serveNext()
    }

    func stop(_ task: any WKURLSchemeTask) {
        guard let request = requests.removeValue(forKey: ObjectIdentifier(task)) else { return }
        request.task = nil
        waiting.removeAll { $0 === request }
    }

    private func serveNext() {
        while freePlaces > 0, !waiting.isEmpty {
            let request = waiting.removeFirst()
            freePlaces -= 1
            Task {
                await answer(request)
                // After a stop, a new task may have the same identity already.
                if requests[request.id] === request { requests[request.id] = nil }
                freePlaces += 1
                serveNext()
            }
        }
    }

    /// The only way to a task. WebKit throws an exception when a stopped one is used, so `stop` takes it away.
    private final class Request {
        let id: ObjectIdentifier
        let asked: URLRequest
        var task: (any WKURLSchemeTask)?

        init(_ task: any WKURLSchemeTask) {
            id = ObjectIdentifier(task)
            asked = task.request
            self.task = task
        }
    }

    private func answer(_ request: Request) async {
        // It may have been stopped before this started.
        guard request.task != nil, let url = request.asked.url else { return }
        let place = FileAccess.document(in: url).flatMap(locate)
        let answer = await onQueue { [access, asked = request.asked] in
            FileAnswer(asked, url, access: access, document: place?.document, folder: place?.folder)
        }
        // Before the place is given up, not whenever the last reference happens to go.
        defer { answer.file?.close() }
        request.task?.didReceive(HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!)

        var position = answer.body.lowerBound
        while request.task != nil, let file = answer.file, position < answer.body.upperBound {
            let piece = position..<min(position + Self.pieceSize, answer.body.upperBound)
            let data = await onQueue { file.read(piece) }
            guard let data, data.count == piece.count else {
                // It got shorter since the length was promised, or its disk is gone.
                request.task?.didFailWithError(URLError(.networkConnectionLost))
                return
            }
            request.task?.didReceive(data)
            position = piece.upperBound
        }
        request.task?.didFinish()
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

/// What a request gets back. Making one waits for the disk.
struct FileAnswer: Sendable {
    private(set) var status = 200
    private(set) var headers = ["Content-Length": "0", "X-Content-Type-Options": "nosniff"]
    /// Nil when there is nothing to send.
    private(set) var file: ServedFile?
    private(set) var body = 0..<0

    init(_ request: URLRequest, _ url: URL, access: FileAccess, document: URL?, folder: URL?) {
        let method = request.httpMethod ?? "GET"
        guard ["GET", "HEAD"].contains(method) else {
            status = 405
            headers["Allow"] = "GET, HEAD"
            return
        }
        // Only the app's own page may read an answer. It reads none but these and drawings.
        if method == "HEAD" { headers["Access-Control-Allow-Origin"] = Self.page }
        let found = document.map { access.open(url, folder: folder, document: $0) } ?? .missing
        let place: URL
        switch found {
        case .allowed(let file): place = file.url
        case .mustAsk(let file): place = file
        case .missing:
            status = 404
            return
        case .failed:
            status = 503
            return
        }
        // By the name of the file itself: a link called a.png can lead to anything.
        guard let type = Self.types[place.pathExtension.lowercased()] else {
            status = 415
            return
        }
        guard case .allowed(let file) = found else {
            status = 403
            return
        }
        let isDrawing = type == Self.drawing
        // A drawing can keep the page busy for minutes. So it goes only to the code that looks through it first, which
        // asks for exactly this. An `<img>` never does, whatever the file is called in the document.
        if isDrawing, method == "GET" {
            guard request.value(forHTTPHeaderField: "Accept") == type else {
                status = 415
                return
            }
            headers["Access-Control-Allow-Origin"] = Self.page
        }
        headers["Content-Type"] = type
        // The page puts it in the address, so that a file that has changed is shown anew.
        headers["ETag"] = "\"\(file.stamp)\""
        headers["Access-Control-Expose-Headers"] = "ETag"
        headers["Accept-Ranges"] = "bytes"
        // Drawings bring their own styles and pictures along, but must not run anything if opened by themselves.
        if isDrawing {
            headers["Content-Security-Policy"] =
                "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; sandbox"
        }
        body = 0..<file.size
        // A range means something for GET only.
        switch method == "GET" ? ByteRange(request.value(forHTTPHeaderField: "Range"), size: file.size) : .whole {
        case .whole: break
        case .part(let part):
            status = 206
            // WebKit takes whatever it is sent, however long the file is. It asks again for what is missing.
            body = part.prefix(Self.longestPart)
            headers["Content-Range"] = "bytes \(body.lowerBound)-\(body.upperBound - 1)/\(file.size)"
        case .unsatisfiable:
            status = 416
            body = 0..<0
            headers["Content-Range"] = "bytes */\(file.size)"
        }
        headers["Content-Length"] = String(body.count)
        if method == "GET" { self.file = file }
    }

    private static let longestPart = 4 * 1024 * 1024
    private static let page = "mid-app://app"
    private static let drawing = "image/svg+xml"

    /// The kinds Preview shows. Anything else is refused, so that a document can't load a page or a script as media.
    static let types = [
        "png": "image/png", "apng": "image/apng", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "heic": "image/heic", "heif": "image/heif", "avif": "image/avif", "bmp": "image/bmp",
        "ico": "image/x-icon", "svg": drawing,
        "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "flac": "audio/flac",
    ]
}

/// The part of a file that a `Range` header asks for.
enum ByteRange: Equatable {
    /// Also for a header that makes no sense or asks for several parts, which may be ignored.
    case whole
    case part(Range<Int>)
    case unsatisfiable

    init(_ header: String?, size: Int) {
        self = .whole
        guard let header, header.lowercased().hasPrefix("bytes=") else { return }
        let ends = header.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2, ends.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return }
        // Only digits, so what is no number is one too large for `Int`.
        let first = ends[0].isEmpty ? nil : Int(ends[0]) ?? .max
        let last = ends[1].isEmpty ? nil : Int(ends[1]) ?? .max
        let start: Int, end: Int
        switch (first, last) {
        case (let first?, let last?):
            guard first <= last else { return }
            (start, end) = (first, min(last, size - 1) + 1)
        case (let first?, nil): (start, end) = (first, size)
        case (nil, let count?): (start, end) = (size - min(count, size), size)
        case (nil, nil): return
        }
        self = start < end && start < size ? .part(start..<end) : .unsatisfiable
    }
}
