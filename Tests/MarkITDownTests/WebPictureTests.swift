import Foundation
import Testing
@testable import MarkITDown

/// Answers in place of the web, so nothing leaves the Mac.
private final class Site: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        func answer(_ type: String?, _ body: String = "bytes", status: Int = 200) {
            var headers = type.map { ["Content-Type": $0] } ?? [:]
            if url.path() != "/endless" { headers["Content-Length"] = String(body.utf8.count) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        func send(to place: String) {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": place])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: place)!), redirectResponse: response)
            // What the app gets if it doesn't want to go there.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
        switch url.path() {
        case "/a.png": answer("image/png")
        case "/badge": answer("image/svg+xml;charset=utf-8", "<svg/>")
        case "/raw.svg": answer("text/plain; charset=utf-8", "<svg/>")
        case "/raw.txt": answer("text/plain")
        case "/page.png": answer("text/html")
        case "/gone.png": answer("image/png", status: 404)
        case "/long.png": answer("image/png", String(repeating: "a", count: 2_000))
        case "/endless": answer("image/png", String(repeating: "a", count: 2_000))
        case "/on": send(to: "https://other.test/a.png")
        case "/down": send(to: "http://other.test/a.png")
        case "/who": answer("image/png", request.value(forHTTPHeaderField: "Cookie") ?? "nobody")
        default: answer(nil, status: 500)
        }
    }
}

private func fetch(_ address: String, largest: Int = 1_000) async -> WebPicture {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Site.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let escaped = address.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    return await WebPicture(URL(string: "mid-web://picture/\(escaped)")!, session: session, largest: largest)
}

@Test(arguments: [
    ("https://site.test/a.png", 200, "image/png"),
    // Badges have no ending that says so, and some sites call everything text.
    ("https://site.test/badge", 200, "image/svg+xml"),
    ("https://site.test/raw.svg", 200, "image/svg+xml"),
    ("https://site.test/raw.txt", 415, ""),
    ("https://site.test/page.png", 415, ""),
    ("https://site.test/gone.png", 502, ""),
    ("https://site.test/long.png", 413, ""),
    ("https://site.test/endless", 413, ""),
    ("https://site.test/on", 200, "image/png"),
])
func aPictureFromTheWebSaysWhatItIs(address: String, status: Int, type: String) async {
    let answer = await fetch(address)
    #expect(answer.status == status)
    #expect(answer.type == type)
    #expect(answer.body.isEmpty == (status != 200))
}

@Test func nothingIsFetchedThatOthersCouldRead() async {
    #expect(await fetch("https://site.test/down").status == 502)
    for address in ["http://site.test/a.png", "file:///etc/hosts", "mid-file://1/a.png", "https:///a.png", "a.png", ""] {
        #expect(await fetch(address).status == 400, "\(address)")
    }
}

@Test func nobodyIsToldWhoAsks() async {
    #expect(await fetch("https://site.test/who").body == Data("nobody".utf8))
}
