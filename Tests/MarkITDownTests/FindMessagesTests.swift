import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

private let file = FileID(URL(filePath: "/tmp/mid-finding-test/a.md"))

@Test func theSampleFindMessagesMeanTheSameInSwift() throws {
    let sample = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fixtures/find.json")
    let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sample)) as? [String: Any])
    let requests: [FindRequest] = [
        .search(7, FindQuery(text: "a+\r\n", matchCase: true, isRegexp: true), move: .next),
        .step(search: 7, forward: false), .replace(search: 7, with: "$1", all: true),
    ]
    // The fourth asks for the selected text, which `EditorBridge.selectedText` does.
    let expected = try #require(json["requests"] as? [[String: Any]])
    #expect(requests.map { NSDictionary(dictionary: $0.forPage) } == expected.prefix(3).map { NSDictionary(dictionary: $0) })
    #expect(NSDictionary(dictionary: FindRequest.close.forPage) == NSDictionary(dictionary: expected[4]))
    let report = try #require(json["report"] as? [String: Any]).merging(["type": "found", "id": "d1"]) { old, _ in old }
    #expect(EditorMessage(report) { _ in file } == .found(file, FindReport(search: 7, count: 41, current: 3)))
}

@Test func malformedFindAndOutlineMessagesAreDropped() {
    let report: [String: Any] = ["type": "found", "id": "d1", "search": 1, "state": "done", "count": 2, "more": false,
                                 "current": 2, "replaced": NSNull()]
    let outline: [String: Any] = ["type": "outline", "id": "d1", "headings": [["level": 1, "text": "", "line": 0]]]
    func isAccepted(_ base: [String: Any], _ key: String, _ value: Any?) -> Bool {
        var body = base
        body[key] = value
        return EditorMessage(body) { $0 == "d1" ? file : nil } != nil
    }
    #expect(isAccepted(report, "replaced", 5) && isAccepted(outline, "headings", []))
    #expect(EditorMessage(outline) { _ in file } == .outline(file, [Heading(level: 1, text: "", line: 0)]))
    for (key, value) in [("id", "d2"), ("search", -1), ("state", "lost"), ("count", 1), ("count", 1.5), ("more", 0),
                         ("current", nil), ("replaced", nil), ("replaced", "1"), ("extra", 1)] as [(String, Any?)] {
        #expect(!isAccepted(report, key, value), "\(key) \(value ?? "missing")")
    }
    for heading in [["level": 0, "text": "", "line": 0], ["level": 7, "text": "", "line": 0], ["level": 1, "text": 1, "line": 0],
                    ["level": 1, "text": "", "line": -1], ["level": 1, "text": ""], ["level": 1, "text": "", "line": 0, "slug": ""]] {
        #expect(!isAccepted(outline, "headings", [heading]), "\(heading)")
    }
}
