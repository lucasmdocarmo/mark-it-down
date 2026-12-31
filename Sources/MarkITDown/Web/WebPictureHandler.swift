import Foundation
import WebKit

/// Fetches pictures from the web, for `mid-web://picture/<the whole address in one piece>`.
///
/// WebKit alone would show whatever a site sends, a drawing that keeps the page busy for minutes too. This way the page
/// learns what it is before anything shows it. Nothing is sent along that says who asks.
final class WebPictureHandler: NSObject, WKURLSchemeHandler {
    private let session: URLSession
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// `protocols` answer instead of the web, in tests.
    init(protocols: [AnyClass] = []) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        // Scrolling back to a picture asks for it again.
        configuration.urlCache = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 0)
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        // Some sites refuse whoever has no name. This is what any web view says.
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)",
            "Accept": "image/*",
        ]
        if !protocols.isEmpty { configuration.protocolClasses = protocols }
        session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) { start(task) }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { stop(task) }

    func start(_ task: any WKURLSchemeTask) {
        let url = task.request.url!, isGet = task.request.httpMethod == "GET"
        // It holds on to `task`, so no other one gets the same identity before this has ended.
        let id = ObjectIdentifier(task)
        running[id] = Task { [session] in
            let answer = isGet ? await WebPicture(url, session: session) : WebPicture(status: 405)
            // WebKit throws an exception when a stopped task is used.
            guard !Task.isCancelled else { return }
            running[id] = nil
            task.didReceive(HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": answer.type, "Content-Length": String(answer.body.count), "X-Content-Type-Options": "nosniff",
                "Access-Control-Allow-Origin": "mid-app://app",
            ])!)
            task.didReceive(answer.body)
            task.didFinish()
        }
    }

    func stop(_ task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

struct WebPicture: Sendable {
    let status: Int
    private(set) var type = ""
    private(set) var body = Data()

    static let largest = 50_000_000

    init(status: Int) { self.status = status }

    init(_ url: URL, session: URLSession, largest: Int = largest) async {
        guard let address = Self.address(in: url) else {
            self.init(status: 400)
            return
        }
        do {
            let (bytes, response) = try await session.bytes(from: address, delegate: OnlySecurely())
            // Whatever is left of it isn't wanted.
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                self.init(status: 502)
                return
            }
            guard let type = Self.type(response.mimeType, of: response.url ?? address) else {
                self.init(status: 415)
                return
            }
            guard response.expectedContentLength <= Int64(largest) else {
                self.init(status: 413)
                return
            }
            var body: [UInt8] = []
            body.reserveCapacity(max(0, Int(response.expectedContentLength)))
            for try await byte in bytes {
                guard body.count < largest else {
                    self.init(status: 413)
                    return
                }
                body.append(byte)
            }
            self.init(status: 200)
            self.type = type
            self.body = Data(body)
        } catch {
            self.init(status: 502)
        }
    }

    static func address(in url: URL) -> URL? {
        let whole = url.absoluteString, start = "mid-web://picture/"
        guard whole.hasPrefix(start), let text = whole.dropFirst(start.count).removingPercentEncoding,
              let address = URL(string: text), isSecure(address)
        else { return nil }
        return address
    }

    fileprivate static func isSecure(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host()?.isEmpty == false
    }

    /// The kinds that Preview shows, and no other. Some sites don't say what they send; then the name has to do.
    static func type(_ said: String?, of url: URL) -> String? {
        switch said?.lowercased() {
        case nil, "", "application/octet-stream", "binary/octet-stream", "text/plain":
            FileAnswer.types[url.pathExtension.lowercased()].flatMap { $0.hasPrefix("image/") ? $0 : nil }
        case "image/jpg": "image/jpeg"
        case "image/vnd.microsoft.icon": "image/x-icon"
        case let type?: type.hasPrefix("image/") && FileAnswer.types.values.contains(type) ? type : nil
        }
    }
}

/// A site may send the app on to another, but not to one that everybody on the way can read.
private final class OnlySecurely: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        WebPicture.isSecure(request.url) ? request : nil
    }
}
