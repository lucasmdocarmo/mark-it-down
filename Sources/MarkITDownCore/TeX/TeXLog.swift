import Foundation

/// Something TeX or BibTeX said about the sources.
public struct TeXProblem: Equatable, Sendable {
    public enum Kind: Int, Comparable, Sendable {
        case error, warning, layout   // layout: over- and underfull boxes
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    public var kind: Kind
    public var path: String?         // as TeX names it
    public var line: Int?            // counted from 1
    public var message: String       // TeX's own, in one line
    public var advice: String?       // in plain words, for common ones
    public var missing: String?      // the file or package that wasn't found
    /// Said by Tectonic, which `tlmgr` installs nothing for.
    public var isTectonic = false

    public init(kind: Kind, path: String? = nil, line: Int? = nil, message: String, advice: String? = nil,
                missing: String? = nil) {
        self.kind = kind
        self.path = path
        self.line = line
        self.message = message
        self.advice = advice
        self.missing = missing
    }
}

/// Reads what TeX leaves behind. The files hold whatever the sources made TeX write, so nothing here trusts them:
/// it works on bytes, keeps a bounded amount and makes a String only of what it keeps.
extension TeXProblem {
    /// What installs the missing package, for a name that is safe to paste into Terminal. Nothing ever runs it.
    public var installCommand: String? {
        // minted would be no use here.
        guard !isTectonic, let missing, missing != "minted.sty",
              let suffix = [".sty", ".cls", ".bst"].first(where: missing.hasSuffix) else { return nil }
        var name = String(missing.dropLast(suffix.count))
        if suffix == ".sty" { name = Self.packages[name] ?? name }
        let plain = name.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || "0123456789-_".unicodeScalars.contains($0)) }
        guard !name.isEmpty, name.first != "-", plain else { return nil }
        return "sudo tlmgr install \(name)"
    }

    /// Common packages whose files are in a package of another name.
    private static let packages = [
        "subcaption": "caption", "tikz": "pgf", "graphicx": "graphics", "longtable": "tools", "array": "tools",
        "tabularx": "tools", "algorithm": "algorithms", "algorithmic": "algorithms", "algpseudocode": "algorithmicx",
    ]

    /// How many `../` the missing file starts with: how far outside the main file's folder it is.
    public var foldersUp: Int {
        (missing ?? "").split(separator: "/", omittingEmptySubsequences: false).prefix { $0 == ".." }.count
    }
}

public enum TeXLog {
    private static let limit = 32 << 20      // of a log; TeX may write a thousand times more
    private static let longest = 1_000       // bytes of one message

    /// At most 200 of each kind; the same message at the same place once.
    public static func problems(in log: Data) -> [TeXProblem] {
        var reader = Reader(lines: Lines(log.prefix(limit)))
        reader.read()
        return reader.found.problems
    }

    /// Tectonic gives the file and line of an error only in what it prints, and its warnings about the text only
    /// in the log, which names no files at errors. So errors come from the first where it has any.
    public static func tectonic(output: Data, log: Data) -> [TeXProblem] {
        var found = Found(), isQuoted = false
        var lines = Lines(output.prefix(4 << 20))
        while let line = lines.next() {
            // Between two lines of `=` it repeats the log.
            if line.starts(with: "=====") { isQuoted.toggle() }
            guard !isQuoted, let match = text(line).wholeMatch(of: #/(error|warning): (.+?):(\d{1,9}): (.*)/#) else {
                continue
            }
            var message = String(match.4)
            if message.hasPrefix("! ") { message.removeFirst(2) }
            found.add(problem(match.1 == "error" ? .error : .warning, message, path: String(match.2),
                              line: Int(match.3)))
        }
        let hasErrors = found.problems.contains { $0.kind == .error }
        for var said in problems(in: log) where !(hasErrors && said.kind == .error) {
            if said.message.hasPrefix("! ") { said.message.removeFirst(2) }
            found.add(said)
        }
        return found.problems.map(font)
    }

    /// XeTeX names a missing font with all it was asked with: `TU/lmr/m/n/8=[lmroman8-regular]:mapping=… at 8.0pt`.
    /// What is looked for among Tectonic's files is the name alone.
    private static func font(_ problem: TeXProblem) -> TeXProblem {
        let message = problem.message
        guard message.hasPrefix("Font "), message.contains("not loadable") || message.contains("not found"),
              let equals = message.firstIndex(of: "=") else { return problem }
        var name = message[message.index(after: equals)...]
        let isQuoted = name.first == "\""
        if isQuoted { name = name.dropFirst() }
        name = name.first == "[" ? name.dropFirst().prefix { $0 != "]" }
            : name.prefix { $0 != ":" && $0 != "\"" && (isQuoted || $0 != " ") }
        var problem = problem
        problem.missing = String(name)
        problem.isTectonic = true
        problem.advice = "Tectonic doesn’t have this font here."
        return problem
    }

    /// The sources TeX went on without, which is no error: `\include` of a file that isn't there.
    public static func skipped(in log: Data) -> [String] {
        String(decoding: log.prefix(limit), as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("No file "), line.hasSuffix(".tex.") else { return nil }
            return String(line.dropFirst(8).dropLast())
        }
    }

    public static func bibliography(in blg: Data) -> [TeXProblem] {
        var lines = Lines(blg.prefix(limit)), found = Found(), previous: Bytes = []
        var pending: TeXProblem?     // a warning or a missing file, whose place may follow on the next line
        func flush() {
            if let problem = pending { found.add(problem) }
            pending = nil
        }
        while let line = lines.next() {
            if line.starts(with: "Warning--") {
                flush()
                pending = problem(.warning, text(line.dropFirst(9)))
            } else if line.starts(with: "I couldn't open database file ") || line.starts(with: "I couldn't open style file ") {
                flush()
                let words = text(line)
                let file = words.components(separatedBy: " file ").dropFirst().joined(separator: " file ")
                pending = problem(.error, words, missing: file)
            } else if let (before, number, file) = location(line) {
                if var waiting = pending {
                    // A database that isn't there is told of at a line of the .aux file, which is no use to anyone.
                    if waiting.missing == nil { (waiting.path, waiting.line) = (file, number) }
                    pending = waiting
                    flush()
                } else {
                    found.add(problem(.error, text(before.isEmpty ? previous[...] : before), path: file, line: number))
                }
            } else if let at = line.find("---while reading file ") {
                flush()
                found.add(problem(.error, text(line[..<at]), path: text(line[(at + 22)...])))
            } else {
                flush()
            }
            previous = Array(line.prefix(longest))
        }
        flush()
        return found.problems
    }

    /// Files read and written, from the `-recorder` list.
    public static func files(in fls: Data) -> (read: Set<String>, written: Set<String>) {
        var lines = Lines(fls.prefix(limit)), read = Set<String>(), written = Set<String>()
        while let line = lines.next() {
            let isInput = line.starts(with: "INPUT ")
            guard isInput || line.starts(with: "OUTPUT ") else { continue }
            var name = line.dropFirst(isInput ? 6 : 7)
            while name.starts(with: "./") { name = name.dropFirst(2) }
            guard !name.isEmpty, name.count <= 4_096 else { continue }
            if isInput {
                if read.count < 50_000 { read.insert(string(name)) }
            } else if written.count < 50_000 {
                written.insert(string(name))
            }
        }
        return (read, written)
    }

    /// `message---line 5 of file refs.bib`, or `--line 5 of file refs.bib` under a warning.
    private static func location(_ line: ArraySlice<UInt8>) -> (before: ArraySlice<UInt8>, line: Int, file: String)? {
        guard let at = line.find("-line "), at > line.startIndex, line[at - 1] == UInt8(ascii: "-") else { return nil }
        var start = at - 1
        while start > line.startIndex, line[start - 1] == UInt8(ascii: "-") { start -= 1 }
        let (number, end) = line.number(at: at + 6)
        guard let number, line[end...].starts(with: " of file ") else { return nil }
        return (line[..<start], number, string(line[(end + 9)...].prefix(4_096)))
    }

    // MARK: - The log

    private struct Reader {
        var lines: Lines
        var found = Found()
        /// The files TeX has open, as places in the log; nil for a parenthesis that opens none.
        private var open: [Range<Int>?] = []
        private var deeper = 0
        private var fatal: TeXProblem?     // "Emergency stop": said only if nothing says why

        init(lines: Lines) { self.lines = lines }

        private var file: String? {
            guard let range = open.last(where: { $0 != nil }) ?? nil else { return nil }
            return string(lines.bytes[range])
        }

        mutating func read() {
            while let line = lines.next() {
                if let error = errorStart(line) {
                    readError(error)
                } else if isWarning(line) {
                    readWarning(line)
                } else if line.starts(with: "Overfull \\") || line.starts(with: "Underfull \\") {
                    readBox(line)
                } else if line.starts(with: "runsystem(") && line.find("...disabled") != nil {
                    add(.warning, text(line))
                } else if line.starts(with: "Missing character: ") {
                    add(.warning, text(line))
                } else if line.starts(with: "(\\end occurred ") {
                    add(.warning, text(line.dropFirst().dropLast(line.last == UInt8(ascii: ")") ? 1 : 0)))
                } else {
                    follow(line)
                }
            }
            if let fatal, !found.problems.contains(where: { $0.kind == .error }) { found.add(fatal) }
        }

        private mutating func add(_ kind: TeXProblem.Kind, _ message: String, line: Int? = nil) {
            // What is said while TeX reads back its own .aux file belongs to no line of the sources.
            let path = file, own = path?.hasSuffix(".aux") == true
            found.add(problem(kind, message, path: own ? nil : path, line: own ? nil : line))
        }

        /// Which file is being read: TeX writes `(name` on opening one and `)` on leaving it.
        private mutating func follow(_ line: ArraySlice<UInt8>) {
            var i = line.startIndex
            while i < line.endIndex {
                if line[i] == UInt8(ascii: "(") {
                    let name = Self.name(line, at: i + 1)
                    if open.count < 2_000 { open.append(name) } else { deeper += 1 }
                    i = name?.upperBound ?? i + 1
                    continue
                }
                if line[i] == UInt8(ascii: ")") {
                    if deeper > 0 { deeper -= 1 } else if !open.isEmpty { open.removeLast() }
                }
                i += 1
            }
        }

        private static let extensions: Set<String> = [
            "tex", "sty", "cls", "clo", "def", "fd", "cfg", "aux", "toc", "lof", "lot", "out", "bbl", "ltx", "mkii",
            "ind", "gls", "nav", "snm", "vrb", "bcf", "lbx", "cbx", "bbx", "tikz", "pgf", "map", "dfu", "enc",
        ]

        /// A name may hold spaces and parentheses, so it ends after the first extension TeX would read.
        private static func name(_ line: ArraySlice<UInt8>, at start: Int) -> Range<Int>? {
            var rest = line[start...]
            if rest.first == UInt8(ascii: "\"") {
                rest = rest.dropFirst()
                guard isPath(rest), let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { return nil }
                return rest.startIndex..<end
            }
            guard isPath(rest) else { return nil }
            var i = rest.startIndex
            let last = min(rest.endIndex, start + 4_096)
            while i < last {
                // The next file opens here. It also keeps a line of openings from being read over and over.
                if rest[i] == UInt8(ascii: "("), isPath(rest[(i + 1)...]) { break }
                if rest[i] == UInt8(ascii: ".") {
                    var end = i + 1
                    while end < last, end - i <= 6, isLetterOrDigit(rest[end]) { end += 1 }
                    if end == last || " )({<[".utf8.contains(rest[end]), extensions.contains(string(rest[(i + 1)..<end])) {
                        return start..<end
                    }
                }
                i += 1
            }
            let end = rest[..<last].firstIndex { " )({".utf8.contains($0) } ?? last
            return start..<end
        }

        private struct ErrorStart {
            var message: ArraySlice<UInt8>
            var path: ArraySlice<UInt8>?
            var line: Int?
            var isFatal: Bool { message.starts(with: "Emergency stop") || message.find("==> Fatal error") != nil }
        }

        /// `./a.tex:12: message` (`-file-line-error`), or `! message` where TeX knows no file.
        private func errorStart(_ line: ArraySlice<UInt8>) -> ErrorStart? {
            if line.first == UInt8(ascii: "!") {
                return ErrorStart(message: line.dropFirst().drop { $0 == 32 })
            }
            var i = line.startIndex
            let last = min(line.endIndex, line.startIndex + 4_096)
            while i < last {
                if line[i] == UInt8(ascii: ":") {
                    let (number, end) = line.number(at: i + 1)
                    if let number, line[end...].starts(with: ": ") {
                        let path = line[..<i]
                        guard Self.isPath(path) || Self.endsAsSource(path) else { return nil }
                        return ErrorStart(message: line[(end + 2)...].drop { $0 == 32 }, path: path, line: number)
                    }
                }
                i += 1
            }
            return nil
        }

        private static func isPath(_ bytes: ArraySlice<UInt8>) -> Bool {
            bytes.starts(with: "./") || bytes.starts(with: "/") || bytes.starts(with: "../")
        }

        private static func endsAsSource(_ bytes: ArraySlice<UInt8>) -> Bool {
            [".tex", ".sty", ".cls", ".ltx", ".bbl"].contains { bytes.suffix(4).elementsEqual($0.utf8) }
        }

        /// A message TeX broke itself goes on indented, or behind the name of the package in parentheses.
        private mutating func continuation(of message: String) -> String {
            var message = message
            for _ in 0..<8 {
                var ahead = lines
                guard let next = ahead.next(), message.utf8.count < longest else { break }
                var rest = next.drop { $0 == 32 }
                if next.first == UInt8(ascii: "("), let close = next.prefix(64).firstIndex(of: UInt8(ascii: ")")),
                   message.contains(" " + string(next[(next.startIndex + 1)..<close]) + " ") {
                    rest = next[(close + 1)...].drop { $0 == 32 }
                } else if !next.starts(with: "  ") || rest.isEmpty {
                    break
                }
                message += " " + text(rest)
                lines = ahead
            }
            return message
        }

        private mutating func readError(_ start: ErrorStart) {
            if found.isFull(.error) { return }
            if start.isFatal {
                if fatal == nil {
                    fatal = problem(.error, text(start.message), path: start.path.map { string($0) } ?? file, line: start.line)
                }
                return
            }
            var message = continuation(of: text(start.message))
            var path = start.path.map { string($0) }, line = start.line

            // Further down, `l.12 ...` shows how far TeX had read.
            var ahead = lines, stopped = false
            for _ in 0..<40 {
                guard let next = ahead.next() else { break }
                if next.starts(with: "l.") {
                    let number = next.number(at: next.startIndex + 2).number
                    guard let number else { continue }
                    if !stopped { message += " " + text(next) }
                    line = line ?? number
                    // The rest of the context and the help have parentheses and messages of their own.
                    lines = ahead
                    skipToBlank()
                    break
                }
                if let other = errorStart(next) {
                    // Without a terminal, a missing file ends in a stop that names the line which asked for it.
                    guard other.isFatal, start.path == nil else { break }
                    path = other.path.map { string($0) } ?? path
                    line = line ?? other.line
                    stopped = true
                }
            }
            found.add(problem(.error, message, path: path ?? file, line: line))
        }

        private mutating func skipToBlank() {
            for _ in 0..<30 {
                var ahead = lines
                guard let next = ahead.next(), errorStart(next) == nil else { return }
                lines = ahead
                if next.allSatisfy({ $0 == 32 }) { return }
            }
        }

        private func isWarning(_ line: ArraySlice<UInt8>) -> Bool {
            if line.starts(with: "LaTeX Warning:") || line.starts(with: "LaTeX Font Warning:")
                || line.starts(with: "pdfTeX warning") { return true }
            guard line.starts(with: "Package ") || line.starts(with: "Class ") || line.starts(with: "Module ") else { return false }
            return line.prefix(100).find(" Warning: ") != nil
        }

        private mutating func readWarning(_ first: ArraySlice<UInt8>) {
            if found.isFull(.warning) { return }
            let message = continuation(of: text(first))
            // Said of a run that another one follows, and summaries of what is listed one by one.
            let left = ["Rerun", "rerun", "(re)run LaTeX", "There were undefined", "There were multiply-defined",
                        "Some font shapes were not available"]
            guard !left.contains(where: message.contains) else { return }
            var line: Int?
            for words in ["on input line ", "at lines "] {
                if let range = message.range(of: words) {
                    line = Int(message[range.upperBound...].prefix { $0.isASCII && $0.isNumber }.prefix(9))
                    break
                }
            }
            add(.warning, message, line: line)
        }

        private mutating func readBox(_ first: ArraySlice<UInt8>) {
            // The words of a horizontal box follow, with whatever parentheses they have, up to an empty line.
            defer { if first.find("\\hbox") != nil { skipToBlank() } }
            if found.isFull(.layout) { return }
            var line: Int?
            if let at = first.find(" at lines ") {
                line = first.number(at: at + 10).number
            } else if let at = first.find(" at line ") {
                line = first.number(at: at + 9).number
            }
            add(.layout, text(first), line: line)
        }
    }

    // MARK: - What is kept

    private struct Found {
        private(set) var problems: [TeXProblem] = []
        private var seen = Set<String>()
        private var counts = [0, 0, 0]

        /// Nothing more of a kind is wanted, so its messages need not be made.
        func isFull(_ kind: TeXProblem.Kind) -> Bool { counts[kind.rawValue] >= 200 }

        mutating func add(_ problem: TeXProblem) {
            guard !isFull(problem.kind),
                  seen.insert("\(problem.kind.rawValue)\u{0}\(problem.path ?? "")\u{0}\(problem.line ?? -1)\u{0}\(problem.message)")
                      .inserted else { return }
            counts[problem.kind.rawValue] += 1
            // Only for what is kept: a log may repeat itself a hundred thousand times.
            problems.append(explained(problem))
        }
    }

    private static func problem(_ kind: TeXProblem.Kind, _ message: String, path: String? = nil, line: Int? = nil,
                                missing: String? = nil) -> TeXProblem {
        TeXProblem(kind: kind, path: path, line: line, message: message, missing: missing)
    }

    /// With what is missing, as the message names it, and the advice.
    private static func explained(_ problem: TeXProblem) -> TeXProblem {
        var problem = problem
        let message = problem.message
        if problem.missing == nil {
            for (before, after) in [("File `", "' not found"), ("find file `", "'"), ("Font ", " not found")] {
                guard let start = message.range(of: before),
                      let end = message.range(of: after, range: start.upperBound..<message.endIndex) else { continue }
                var name = String(message[start.upperBound..<end.lowerBound])
                if before == "Font " { name = String(name.prefix { $0 != " " }) }
                // pdfLaTeX asks another program to turn an .eps into a PDF, and then misses the PDF.
                if name.hasSuffix("-eps-converted-to.pdf") { name = name.dropLast(21) + ".eps" }
                problem.missing = name
                break
            }
        }
        problem.advice = advice(for: message, missing: problem.missing)
        return problem
    }

    private static func advice(for message: String, missing: String?) -> String? {
        func says(_ words: String...) -> Bool { words.contains(where: message.contains) }
        let minted = "minted runs another program, which is not allowed here. The listings package works without one."
        let eps = "This cannot read an .eps picture here. Convert it to .pdf and include that."
        let write18 = "This needs to run another program, which is not allowed here."

        if says("Package minted") || missing == "minted.sty" { return minted }
        if says("tikz", "externaliz") && says("system call", "externaliz") {
            return "Remove \\tikzexternalize: it runs TeX from inside TeX, which is not allowed here."
        }
        if missing?.lowercased().hasSuffix(".eps") == true || says("graphics extension: .eps", "epstopdf") { return eps }
        if says("\\write18", "shell-escape", "shell escape", "runsystem(") { return write18 }
        if let missing {
            if message.contains("Font ") && !message.contains("File `") {
                return "This TeX does not have the font. Install the package that brings it with tlmgr."
            }
            if missing.hasPrefix("../") || missing.hasPrefix("/") {
                return "The file is outside the folder that is compiled. Move it inside, or compile from a folder higher up."
            }
            for suffix in [".sty", ".cls", ".bst"] where missing.hasSuffix(suffix) {
                // Only a plain name goes into a command someone may paste into Terminal.
                let package = missing.dropLast(suffix.count)
                guard !package.isEmpty, package.utf8.allSatisfy({ isLetterOrDigit($0) || $0 == UInt8(ascii: "-") }),
                      package.first != "-" else { break }
                return "Install it in Terminal: sudo tlmgr install \(package)"
            }
            return "Check the name, and that the file is in the project folder."
        }
        if says("Undefined control sequence") {
            return "TeX does not know this command. Check its spelling, or load the package that defines it."
        }
        if says("Missing $ inserted") { return "Something that works only in math is outside $…$." }
        if says("Missing } inserted", "File ended while scanning", "ended by \\end{", "\\end occurred", "Too many }",
                "Extra }", "Runaway argument") {
            return "A { or \\begin is not closed, or is closed once too often."
        }
        if says("Citation `") && says("undefined") || says("find a database entry") {
            return "No entry has this key. Check it against the .bib file."
        }
        if says("Reference `") && says("undefined") { return "No \\label has this name." }
        if says("Unicode character", "Missing character") {
            return "The font or encoding lacks this character. Use XeLaTeX or LuaLaTeX with a font that has it."
        }
        return nil
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    /// UTF-8, or else Latin-1: pdfTeX copies the bytes of the sources as they are.
    private static func string(_ bytes: ArraySlice<UInt8>) -> String {
        String(validating: bytes, as: UTF8.self) ?? String(bytes.map { Character(Unicode.Scalar($0)) })
    }

    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        var bytes = bytes.prefix(TeXLog.longest)
        while let last = bytes.last, last == 32 || last == 13 { bytes = bytes.dropLast() }
        // A cut may have split a character.
        if bytes.count == TeXLog.longest {
            while let last = bytes.last, last & 0xC0 == 0x80 { bytes = bytes.dropLast() }
            if let last = bytes.last, last >= 0xC0 { bytes = bytes.dropLast() }
        }
        return string(bytes)
    }

    private typealias Bytes = [UInt8]

    /// Lines one at a time, without a list of them: a copy of this looks ahead.
    private struct Lines {
        let bytes: Bytes
        private var position = 0

        init(_ data: Data) { bytes = Bytes(data) }

        mutating func next() -> ArraySlice<UInt8>? {
            guard position < bytes.count else { return nil }
            let end = bytes[position...].firstIndex(of: 10) ?? bytes.count
            var line = bytes[position..<end]
            position = end + 1
            if line.last == 13 { line = line.dropLast() }
            return line
        }
    }
}

private extension ArraySlice<UInt8> {
    func starts(with words: StaticString) -> Bool {
        words.withUTF8Buffer { starts(with: $0) }
    }

    func find(_ words: StaticString) -> Int? {
        words.withUTF8Buffer { words in
            guard let first = words.first, count >= words.count else { return nil }
            var i = startIndex
            while i <= endIndex - words.count {
                if self[i] == first, self[i..<(i + words.count)].elementsEqual(words) { return i }
                i += 1
            }
            return nil
        }
    }

    /// The digits at `start`, and where they end. Nil without digits or with more than nine.
    func number(at start: Int) -> (number: Int?, end: Int) {
        var i = start, value = 0
        while i < endIndex, (48...57).contains(self[i]), i - start < 10 {
            value = value * 10 + Int(self[i] - 48)
            i += 1
        }
        return (i == start || i - start > 9 ? nil : value, i)
    }
}
