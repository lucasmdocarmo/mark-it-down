import Foundation

/// What one file holds of the index, in the order it stands there.
struct TeXItem: Equatable, Sendable {
    enum What: Equatable, Sendable {
        case section(level: Int, title: String)
        case include(String)
        case label(String)
        case cite(TeXIndex.Cite)
        /// `body` is nil where KaTeX can't take the definition.
        case command(String, body: String?, provides: Bool)
        case environment(String)
    }

    /// Counted from 0.
    var line: Int
    var what: What
}

/// Reads a source or a bibliography from its bytes, once from front to back. No search goes far, so that a file of
/// open braces doesn't take for ever, and nothing recurses.
struct TeXReader {
    private static let reach = 4096
    private static let levels = ["part": 1, "chapter": 2, "section": 3, "subsection": 4, "subsubsection": 5,
                                 "paragraph": 6, "subparagraph": 6]
    private static let verbatim: Set = ["verbatim", "verbatim*", "Verbatim", "lstlisting", "minted", "comment",
                                        "filecontents", "filecontents*"]

    private let bytes: [UInt8]
    private var i = 0
    private var items: [TeXItem] = []
    private var counted = 0, lines = 0
    /// How many of each kind, so that one file can't fill the memory.
    private var counts = [Int](repeating: 0, count: 6)

    private init(_ bytes: [UInt8]) { self.bytes = bytes }

    static func tex(_ bytes: [UInt8]) -> [TeXItem] {
        var reader = TeXReader(bytes)
        reader.readTeX()
        return reader.items
    }

    static func bib(_ bytes: [UInt8]) -> [TeXItem] {
        var reader = TeXReader(bytes)
        reader.readBib()
        return reader.items
    }

    // MARK: - Bytes

    /// The line of `position`, which is never before the one asked for last.
    private mutating func line(of position: Int) -> Int {
        while counted < position {
            if bytes[counted] == 10 || bytes[counted] == 13 && !(counted + 1 < bytes.count && bytes[counted + 1] == 10) {
                lines += 1
            }
            counted += 1
        }
        return lines
    }

    private mutating func add(_ what: TeXItem.What, at position: Int) {
        let kind: Int, most: Int
        switch what {
        case .section: (kind, most) = (0, TeXIndex.mostSections)
        case .include: (kind, most) = (1, TeXIndex.mostFiles)
        case .label: (kind, most) = (2, TeXIndex.mostLabels)
        case .cite: (kind, most) = (3, TeXIndex.mostCites)
        case .command: (kind, most) = (4, TeXIndex.mostCommands)
        case .environment: (kind, most) = (5, TeXIndex.mostEnvironments)
        }
        guard counts[kind] < most else { return }
        counts[kind] += 1
        items.append(TeXItem(line: line(of: position), what: what))
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }

    private mutating func skip(_ set: String) {
        while i < bytes.count, set.utf8.contains(bytes[i]) { i += 1 }
    }

    private func has(_ character: Character) -> Bool { i < bytes.count && bytes[i] == character.asciiValue }

    /// The letters that come next.
    private mutating func word() -> String {
        let start = i
        while i < bytes.count, Self.isLetter(bytes[i]) { i += 1 }
        return String(decoding: bytes[start..<i], as: UTF8.self)
    }

    /// What is inside the braces, or brackets, that start here. Moves behind them.
    private mutating func group(_ opening: Character = "{", _ closing: Character = "}") -> Range<Int>? {
        guard has(opening) else { return nil }
        var depth = 0, braces = 0, j = i
        let end = min(i + Self.reach, bytes.count)
        while j < end {
            let byte = bytes[j]
            if byte == UInt8(ascii: "\\") {
                j += 2
                continue
            }
            if byte == UInt8(ascii: "%") {
                while j < end, bytes[j] != 10, bytes[j] != 13 { j += 1 }
                continue
            }
            if opening != "{" {
                // A "]" in braces ends no option.
                if byte == UInt8(ascii: "{") { braces += 1 }
                if byte == UInt8(ascii: "}") { braces -= 1 }
            }
            if braces == 0, byte == opening.asciiValue { depth += 1 }
            if braces == 0, byte == closing.asciiValue {
                depth -= 1
                if depth == 0 {
                    let inside = (i + 1)..<j
                    i = j + 1
                    return inside
                }
            }
            j += 1
        }
        return nil
    }

    /// The text in `range`, without its comments.
    private func written(_ range: Range<Int>) -> String {
        var out: [UInt8] = [], j = range.lowerBound
        while j < range.upperBound {
            if bytes[j] == UInt8(ascii: "\\"), j + 1 < range.upperBound {
                out += bytes[j...(j + 1)]
                j += 2
                continue
            }
            if bytes[j] == UInt8(ascii: "%") {
                while j < range.upperBound, bytes[j] != 10, bytes[j] != 13 { j += 1 }
                continue
            }
            out.append(bytes[j])
            j += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// What stands in the braces that come next, after any options.
    private mutating func argument() -> String? {
        skip(" \t\r\n")
        while has("[") {
            guard group("[", "]") != nil else { return nil }
            skip(" \t\r\n")
        }
        return group().map(written)
    }

    private static func short(_ text: String) -> String { String(text.prefix(TeXIndex.longestText)) }

    /// A name, as of a label or an environment: one line, and nothing a macro would still have to fill in.
    private static func name(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              !text.contains(where: { $0 == "#" || $0 == "\\" || $0.isNewline }) else { return nil }
        return short(text)
    }

    // MARK: - Titles

    private static let dropped: Set = ["label", "footnote", "footnotemark", "cite", "citep", "citet", "ref",
                                       "eqref", "index", "vspace", "hspace"]

    /// The title as plain text: simple commands taken off, what they wrap kept.
    private static func plain(_ text: String) -> String {
        var reader = TeXReader(Array(text.utf8)), out: [UInt8] = []
        while reader.i < reader.bytes.count {
            let byte = reader.bytes[reader.i]
            reader.i += 1
            switch byte {
            case UInt8(ascii: "\\"):
                let name = reader.word()
                if name.isEmpty {
                    guard reader.i < reader.bytes.count else { break }
                    let sign = reader.bytes[reader.i]
                    reader.i += 1
                    out.append("&%_#${}".utf8.contains(sign) ? sign : 32)
                } else if name == "LaTeX" || name == "TeX" {
                    out += Array(name.utf8)
                } else if name == "texorpdfstring" {
                    // The second is the plain one.
                    _ = reader.argument()
                } else if dropped.contains(name) {
                    _ = reader.argument()
                }
            case UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "$"): break
            case UInt8(ascii: "~"), 9, 10, 13: out.append(32)
            default: out.append(byte)
            }
        }
        return short(String(decoding: out, as: UTF8.self).split(separator: " ").joined(separator: " "))
    }

    // MARK: - Sources

    private mutating func readTeX() {
        let data = Data(bytes)
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%") {
                while i < bytes.count, bytes[i] != 10, bytes[i] != 13 { i += 1 }
                continue
            }
            guard bytes[i] == UInt8(ascii: "\\") else {
                i += 1
                continue
            }
            let start = i
            i += 1
            let command = word()
            if command.isEmpty {
                i += 1
                continue
            }
            if let level = Self.levels[command] {
                // Read ahead and come back: a label may stand in the title.
                let after = i
                skip("* \t\r\n")
                if has("[") {
                    _ = group("[", "]")
                    skip(" \t\r\n")
                }
                if let inside = group() { add(.section(level: level, title: Self.plain(written(inside))), at: start) }
                i = after
                continue
            }
            switch command {
            case "verb":
                skip("*")
                guard i < bytes.count else { break }
                let end = bytes[i]
                i += 1
                while i < bytes.count, bytes[i] != end, bytes[i] != 10, bytes[i] != 13 { i += 1 }
                i += 1
            case "begin":
                guard let environment = argumentNow(), Self.verbatim.contains(environment) else { break }
                let closing = Data("\\end{\(environment)}".utf8)
                i = data.range(of: closing, in: i..<bytes.count)?.upperBound ?? bytes.count
            case "input":
                skip(" \t")
                if has("{") {
                    include(argument(), at: start)
                } else {
                    // As plain TeX writes it: the name ends at a space.
                    let from = i
                    while i < bytes.count, !" \t\r\n\\%{}".utf8.contains(bytes[i]) { i += 1 }
                    include(String(decoding: bytes[from..<i], as: UTF8.self), at: start)
                }
            case "include", "subfile":
                include(argument(), at: start)
            case "import", "subimport":
                skip("*")
                if let folder = argument(), let file = argument() {
                    include((Self.bare(folder) as NSString).appendingPathComponent(Self.bare(file)), at: start)
                }
            case "label":
                if let label = Self.name(argument()) { add(.label(label), at: start) }
            case "bibitem":
                if let key = Self.name(argument()) {
                    add(.cite(.init(key: key, title: "", author: "", year: "")), at: start)
                }
            case "newcommand", "renewcommand", "providecommand":
                define(provides: command == "providecommand", at: start)
            case "DeclareMathOperator":
                let starred = has("*")
                skip("*")
                guard let name = commandName(), let text = argument() else { break }
                let body = "\\operatorname\(starred ? "*" : ""){\(text)}"
                add(.command(name, body: body.count <= TeXIndex.longestBody ? body : nil, provides: false), at: start)
            case "def":
                skip(" \t")
                guard has("\\"), let name = commandName() else { break }
                var count = 1
                while has("#"), i + 1 < bytes.count, bytes[i + 1] == UInt8(48 + min(count, 9)) {
                    i += 2
                    count += 1
                }
                guard let inside = group() else { break }
                add(.command(name, body: body(inside), provides: false), at: start)
            case "newenvironment", "renewenvironment":
                skip("*")
                guard let name = Self.name(argumentNow()) else { break }
                add(.environment(name), at: start)
                // What it begins and ends with is not part of the document here.
                _ = argument()
                _ = argument()
            case "newtheorem":
                skip("*")
                if let name = Self.name(argumentNow()) { add(.environment(name), at: start) }
            default: break
            }
        }
    }

    /// The braces right here, without looking past options.
    private mutating func argumentNow() -> String? {
        skip(" \t")
        return group().map(written)
    }

    private static func bare(_ written: String) -> String {
        written.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "")
    }

    private mutating func include(_ written: String?, at start: Int) {
        guard let name = written.map(Self.bare), !name.isEmpty, name.utf8.count < 1024 else { return }
        add(.include(name), at: start)
    }

    private func body(_ inside: Range<Int>) -> String? {
        let text = written(inside)
        return text.count <= TeXIndex.longestBody ? text : nil
    }

    /// `\name` or `{\name}`, without the backslash.
    private mutating func commandName() -> String? {
        skip(" \t\r\n")
        let braced = has("{")
        if braced { i += 1 }
        skip(" \t")
        guard has("\\") else { return nil }
        i += 1
        let name = word()
        // With "@" it is a package's own.
        guard !name.isEmpty, name.count <= TeXIndex.longestText, !has("@") else { return nil }
        if braced {
            skip(" \t")
            guard has("}") else { return nil }
            i += 1
        }
        return name
    }

    private mutating func define(provides: Bool, at start: Int) {
        skip("*")
        guard let name = commandName() else { return }
        skip(" \t\r\n")
        var options = 0
        while has("["), group("[", "]") != nil {
            options += 1
            skip(" \t\r\n")
        }
        guard let inside = group() else { return }
        // KaTeX's macros can't have an argument that may be left out.
        add(.command(name, body: options < 2 ? body(inside) : nil, provides: provides), at: start)
    }

    // MARK: - Bibliographies

    private mutating func readBib() {
        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "@") else {
                i += 1
                continue
            }
            let start = i
            i += 1
            let type = word().lowercased()
            skip(" \t\r\n")
            guard has("{") || has("(") else { continue }
            // What a comment holds is no entry, even if it looks like one.
            if type == "comment", has("{"), group() != nil { continue }
            i += 1
            guard !type.isEmpty, !["comment", "string", "preamble"].contains(type) else { continue }
            skip(" \t\r\n")
            let from = i
            while i < bytes.count, i - from < Self.reach, !",}) \t\r\n".utf8.contains(bytes[i]) { i += 1 }
            let key = Self.short(String(decoding: bytes[from..<i], as: UTF8.self))
            guard !key.isEmpty else { continue }
            var fields: [String: String] = [:]
            while i < bytes.count {
                skip(" \t\r\n,")
                let from = i
                while i < bytes.count, Self.isLetter(bytes[i]) || "-_:".utf8.contains(bytes[i]) { i += 1 }
                let field = String(decoding: bytes[from..<i], as: UTF8.self).lowercased()
                skip(" \t\r\n")
                // The entry's end, or nothing this understands.
                guard !field.isEmpty, has("=") else { break }
                i += 1
                let isWanted = field == "title" || field == "author" || field == "year"
                guard let value = value(keeping: isWanted) else { break }
                if isWanted { fields[field] = Self.plain(value) }
            }
            add(.cite(.init(key: key, title: fields["title"] ?? "", author: fields["author"] ?? "",
                            year: fields["year"] ?? "")), at: start)
        }
    }

    /// A value in braces, in quotes or bare, or several joined by "#". Nil where it doesn't end: the entry is over.
    private mutating func value(keeping: Bool) -> String? {
        var out: [UInt8] = []
        repeat {
            skip(" \t\r\n#")
            guard i < bytes.count else { return nil }
            let quoted = has("\"")
            if quoted || has("{") {
                var depth = 0
                i += 1
                while true {
                    guard i < bytes.count else { return nil }
                    let byte = bytes[i]
                    if depth == 0, byte == UInt8(ascii: quoted ? "\"" : "}") { break }
                    if byte == UInt8(ascii: "{") { depth += 1 }
                    if byte == UInt8(ascii: "}") { depth -= 1 }
                    // A line that starts an entry: this one lacks its end.
                    if byte == UInt8(ascii: "@"), bytes[i - 1] == 10 { return nil }
                    if keeping, out.count < Self.reach { out.append(byte) }
                    if byte == UInt8(ascii: "\\"), i + 1 < bytes.count {
                        i += 1
                        if keeping, out.count < Self.reach { out.append(bytes[i]) }
                    }
                    i += 1
                }
                i += 1
            } else {
                let from = i
                while i < bytes.count, !",}#) \t\r\n".utf8.contains(bytes[i]) { i += 1 }
                guard i > from else { return nil }
                if keeping { out += bytes[from..<min(i, from + Self.reach)] }
            }
            skip(" \t\r\n")
        } while has("#")
        return String(decoding: out, as: UTF8.self)
    }
}
