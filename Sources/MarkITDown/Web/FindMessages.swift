import Foundation

// What the find bar and the page say to each other. The page's side is web/src/editor/find-messages.ts.

struct FindQuery: Equatable {
    /// Taken as it is, unless it is a regular expression.
    var text = ""
    var matchCase = false, wholeWord = false, isRegexp = false
}

/// Where a new search goes: nowhere, to the first match at the cursor or after it, or from the selected text on to
/// the next or the previous one.
enum FindMove: String {
    case stay, here, next, previous
}

/// `search` is the number of a search. Each has a higher one than those before.
enum FindRequest: Equatable {
    case search(Int, FindQuery, move: FindMove)
    case step(search: Int, forward: Bool)
    /// The current match, or all of them as one step to undo.
    case replace(search: Int, with: String, all: Bool)
    case close

    var forPage: [String: Any] {
        switch self {
        case .search(let search, let query, let move):
            ["do": "search", "search": search, "move": move.rawValue, "query": [
                "text": Self.clean(query.text), "matchCase": query.matchCase, "wholeWord": query.wholeWord,
                "regexp": query.isRegexp,
            ] as [String: Any]]
        case .step(let search, let forward):
            ["do": "step", "search": search, "forward": forward]
        case .replace(let search, let text, let all):
            ["do": "replace", "search": search, "with": Self.clean(text), "all": all]
        case .close:
            ["do": "close"]
        }
    }

    /// Pasted text can have any line ends, and half a character.
    private static func clean(_ text: String) -> String {
        String(decoding: text.utf16, as: UTF16.self)
            .replacing("\r\n", with: "\n").replacing("\r", with: "\n")
    }
}

struct FindReport: Equatable {
    enum State: String {
        case busy, done, invalid
        /// It took too long.
        case stopped
        /// Done, but the text had changed before anything could be replaced, so nothing was.
        case changed
    }

    var search: Int
    var state = State.done
    /// At most 10,000; `more` says that there are others.
    var count = 0
    var more = false
    /// Which match is the current one, counted from 1, or 0.
    var current = 0
    /// After a Replace All, how many it replaced.
    var replaced: Int?
}

extension FindReport {
    init?(page body: [String: Any]) {
        guard body.count == 8, let search = wholeNumber(body["search"]),
              let state = (body["state"] as? String).flatMap(State.init(rawValue:)),
              let count = wholeNumber(body["count"]), let more = flag(body["more"]),
              let current = wholeNumber(body["current"]), more || current <= count,
              let replaced = body["replaced"], replaced is NSNull || wholeNumber(replaced) != nil
        else { return nil }
        self.init(search: search, state: state, count: count, more: more, current: current,
                  replaced: wholeNumber(replaced))
    }
}

/// A line of the outline.
struct Heading: Equatable {
    /// From 1 to 6.
    let level: Int
    let text: String
    /// Counted from 0.
    let line: Int
}

extension Heading {
    init?(page value: Any) {
        guard let value = value as? [String: Any], value.count == 3, let text = value["text"] as? String,
              let level = wholeNumber(value["level"]), (1...6).contains(level), let line = wholeNumber(value["line"])
        else { return nil }
        self.init(level: level, text: text, line: line)
    }
}
