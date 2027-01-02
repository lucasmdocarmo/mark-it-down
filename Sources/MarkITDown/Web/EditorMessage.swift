import Foundation
import MarkITDownCore

/// What the page tells the app. The page's side is web/src/bridge.ts.
enum EditorMessage: Equatable {
    case ready
    /// The file's mirror already has this change.
    case edit(FileID, version: Int, length: Int, edits: [TextEdit])
    case view(FileID, ViewState)
    case stats(FileID, words: Int)
    case found(FileID, FindReport)
    case outline(FileID, [Heading])
    /// The owner clicked a link, or the Open button of something that can't be shown. The address is as the document
    /// has it: only `LinkTarget` may say what it means.
    case link(FileID, String)
    /// The owner wants to see a picture, video or sound outside the folders the document may show things from.
    case askAccess(FileID, path: String)
    /// A formula of Preview was clicked with the right button. Its LaTeX, with the dollar signs.
    case formula(FileID, latex: String)

    /// Nil unless `body` is exactly one of the messages, about a file that `file` knows by its id.
    init?(_ body: Any, file: (String) -> FileID?) {
        guard let body = body as? [String: Any] else { return nil }
        if body["type"] as? String == "ready", body.count == 1 {
            self = .ready
            return
        }
        guard let id = body["id"] as? String, let file = file(id) else { return nil }
        switch body["type"] as? String {
        case "edit":
            guard body.count == 5, let version = wholeNumber(body["version"]), let length = wholeNumber(body["length"]),
                  let list = body["edits"] as? [Any]
            else { return nil }
            let edits = list.compactMap(TextEdit.init(page:))
            guard edits.count == list.count else { return nil }
            self = .edit(file, version: version, length: length, edits: edits)
        case "view":
            guard body.count == 3, let state = ViewState(page: body["view"]) else { return nil }
            self = .view(file, state)
        case "stats":
            guard body.count == 3, let words = wholeNumber(body["words"]) else { return nil }
            self = .stats(file, words: words)
        case "found":
            guard let report = FindReport(page: body) else { return nil }
            self = .found(file, report)
        case "outline":
            guard body.count == 3, let list = body["headings"] as? [Any] else { return nil }
            let headings = list.compactMap(Heading.init(page:))
            guard headings.count == list.count else { return nil }
            self = .outline(file, headings)
        case "link":
            guard body.count == 3, let href = body["href"] as? String else { return nil }
            self = .link(file, href)
        case "askAccess":
            guard body.count == 3, let path = body["path"] as? String else { return nil }
            self = .askAccess(file, path: path)
        case "formula":
            guard body.count == 3, let latex = body["latex"] as? String else { return nil }
            self = .formula(file, latex: latex)
        default:
            return nil
        }
    }
}

/// Larger than any offset in a file the app opens, and small enough that sums cannot overflow.
private let largestNumber = Int(Int32.max)

func wholeNumber(_ value: Any?) -> Int? {
    guard let number = number(value), let whole = Int(exactly: number), (0...largestNumber).contains(whole)
    else { return nil }
    return whole
}

func flag(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, isBoolean(number) else { return nil }
    return number.boolValue
}

private func number(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
    return number.doubleValue
}

/// `true` also passes for the number 1 otherwise, and the other way round.
private func isBoolean(_ number: NSNumber) -> Bool {
    CFGetTypeID(number) == CFBooleanGetTypeID()
}

extension TextEdit {
    fileprivate init?(page value: Any) {
        guard let value = value as? [String: Any], value.count == 3, let insert = value["insert"] as? String,
              let from = wholeNumber(value["from"]), let to = wholeNumber(value["to"])
        else { return nil }
        self.init(from: from, to: to, insert: insert)
    }
}

extension ViewState {
    /// Strict, unlike decoding a saved session, which makes the best of what it finds.
    init?(page value: Any?) {
        guard let value = value as? [String: Any], value.count == 6,
              let mode = (value["mode"] as? String).flatMap(ViewMode.init(rawValue:)),
              let anchor = wholeNumber(value["anchor"]), let head = wholeNumber(value["head"]),
              let topLine = wholeNumber(value["topLine"]),
              let topOffset = number(value["topOffset"]), topOffset >= 0, topOffset.isFinite,
              let readOnly = flag(value["readOnly"])
        else { return nil }
        self.init(mode: mode, anchor: anchor, head: head, topLine: topLine, topOffset: topOffset,
                  readOnly: readOnly)
    }

    func forPage() throws -> [String: Any] {
        var view = self
        view.mode = mode.forPage
        return try JSONSerialization.jsonObject(with: JSONEncoder().encode(view)) as! [String: Any]
    }
}

extension ViewMode {
    /// The page knows contents and preview only; beside the PDF it shows the contents.
    var forPage: ViewMode { self == .preview ? .preview : .contents }
}
