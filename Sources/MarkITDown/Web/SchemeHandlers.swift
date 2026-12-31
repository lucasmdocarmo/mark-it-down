import MarkITDownCore
import UniformTypeIdentifiers
import WebKit

/// Serves `mid-app://app/…` from the app's own web files and nothing else.
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Pictures from the web come through the app alone. Of video and sound WebKit needs only parts, so it asks itself.
    nonisolated static func contentPolicy(loadsWebMedia: Bool) -> String {
        return [
            "default-src 'none'",
            "script-src mid-app: 'wasm-unsafe-eval'",
            "style-src mid-app: 'unsafe-inline'",
            "font-src mid-app:",
            "connect-src mid-app: mid-file:\(loadsWebMedia ? " mid-web:" : "")",
            "img-src mid-app: mid-file: data: blob:",
            "media-src mid-file:\(loadsWebMedia ? " https:" : "")",
            "base-uri 'none'",
            "form-action 'none'",
            "frame-src 'none'",
        ].joined(separator: "; ")
    }

    private let root: URL
    private let contentPolicy: String

    init(root: URL, loadsWebMedia: Bool = true) {
        self.root = root
        contentPolicy = Self.contentPolicy(loadsWebMedia: loadsWebMedia)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        let file = BundlePath.resolve(url, in: root)
        let body = file.flatMap { try? Data(contentsOf: $0) }

        var headers = ["Content-Length": String(body?.count ?? 0)]
        if let file, body != nil {
            // Module scripts are refused without a script type.
            let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
            headers["Content-Type"] = type ?? "application/octet-stream"
            // A worker has the policy of its own script, not the page's.
            if type == "text/html" || type == "text/javascript" { headers["Content-Security-Policy"] = contentPolicy }
        }
        task.didReceive(HTTPURLResponse(
            url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(body ?? Data())
        task.didFinish()
    }

    // Every request is answered inside `start`, so there is never one left to cancel.
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
