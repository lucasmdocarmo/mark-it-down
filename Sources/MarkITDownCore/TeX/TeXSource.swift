import Foundation

/// What one source says, read from its bytes. Comments and `\verb` are skipped; only the first 1 MB is read.
public struct TeXSource: Equatable, Sendable {
    static let limit = 1 << 20

    /// `\documentclass` outside a comment.
    public var isMain = false
    /// `% !TeX root = …`
    public var root: String?
    /// `% !TeX program = …`, or `TS-program`.
    public var program: TeXEngine?
    /// What `\input`, `\include`, `\subfile`, `\import` and `\subimport` name, as written.
    public var includes: [String] = []
    public var engineByPackage: TeXEngine?

    public init(_ data: Data) {
        var bytes = [UInt8](data.prefix(Self.limit))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        readMagicComments(bytes)
        readCommands(bytes)
    }

    private mutating func readMagicComments(_ bytes: [UInt8]) {
        // A line may end in "\r\n", "\n" or "\r".
        let text = String(decoding: bytes.prefix(1 << 16), as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        for line in text.split(maxSplits: 20, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(20) {
            var rest = line.drop(while: \.isWhitespace)
            guard rest.first == "%" else { continue }
            rest = rest.drop { $0 == "%" || $0.isWhitespace }
            guard rest.prefix(4).lowercased() == "!tex", let equals = rest.firstIndex(of: "=") else { continue }
            let key = rest[..<equals].dropFirst(4).trimmingCharacters(in: .whitespaces).lowercased()
            let value = rest[rest.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch key {
            case "root": root = root ?? value
            case "program", "ts-program": program = program ?? TeXEngine(rawValue: value.lowercased())
            default: break
            }
        }
    }

    /// What is printed as it is there names nothing and starts no comment.
    private static let verbatim: Set = ["verbatim", "verbatim*", "Verbatim", "lstlisting", "minted", "comment",
                                        "filecontents", "filecontents*"]

    private mutating func readCommands(_ bytes: [UInt8]) {
        var i = 0
        let data = Data(bytes)

        func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
        func skip(_ set: String) {
            while i < bytes.count, set.utf8.contains(bytes[i]) { i += 1 }
        }
        /// Where `end` closes what starts here. Not looked for far: no name or list of options is that long, and a
        /// file of open braces must not take for ever.
        func closing(_ end: Character) -> Int? {
            bytes[i..<min(i + 4096, bytes.count)].firstIndex(of: end.asciiValue!)
        }
        /// What stands between the braces that come next, after any options in brackets, without its comments.
        func argument() -> String? {
            skip(" \t\r\n")
            if i < bytes.count, bytes[i] == UInt8(ascii: "[") {
                guard let end = closing("]") else { return nil }
                i = end + 1
                skip(" \t\r\n")
            }
            guard i < bytes.count, bytes[i] == UInt8(ascii: "{"),
                  let end = closing("}") else { return nil }
            defer { i = end + 1 }
            return String(decoding: bytes[(i + 1)..<end], as: UTF8.self)
                .split(whereSeparator: \.isNewline).map { $0.prefix { $0 != "%" } }.joined()
        }
        func name(_ written: String) -> String {
            written.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "")
        }
        func include(_ written: String) {
            let written = name(written)
            if !written.isEmpty { includes.append(written) }
        }

        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "%") {
                while i < bytes.count, bytes[i] != 10, bytes[i] != 13 { i += 1 }
                continue
            }
            guard bytes[i] == UInt8(ascii: "\\") else {
                i += 1
                continue
            }
            i += 1
            let start = i
            while i < bytes.count, isLetter(bytes[i]) { i += 1 }
            // A sign after the backslash, as in "\%" and "\\", is all there is to the command.
            guard i > start else {
                i += 1
                continue
            }
            switch String(decoding: bytes[start..<i], as: UTF8.self) {
            case "verb":
                skip("*")
                guard i < bytes.count else { break }
                let end = bytes[i]
                i += 1
                while i < bytes.count, bytes[i] != end, bytes[i] != 10, bytes[i] != 13 { i += 1 }
                i += 1
            case "begin":
                guard let environment = argument(), Self.verbatim.contains(environment) else { break }
                let closing = Data("\\end{\(environment)}".utf8)
                i = data.range(of: closing, in: i..<bytes.count)?.upperBound ?? bytes.count
            case "documentclass":
                isMain = true
            case "input":
                skip(" \t")
                if i < bytes.count, bytes[i] == UInt8(ascii: "{") {
                    argument().map(include)
                } else {
                    // As plain TeX writes it: the name ends at a space.
                    let start = i
                    while i < bytes.count, !" \t\r\n\\%{}".utf8.contains(bytes[i]) { i += 1 }
                    include(String(decoding: bytes[start..<i], as: UTF8.self))
                }
            case "include", "subfile":
                argument().map(include)
            case "import", "subimport":
                skip("*")
                if let folder = argument(), let file = argument() {
                    include((name(folder) as NSString).appendingPathComponent(name(file)))
                }
            case "usepackage", "RequirePackage":
                for package in argument()?.split(separator: ",").map({ name(String($0)) }) ?? [] {
                    switch package {
                    // Lua's own wins: it can load fonts too.
                    case "luacode", "luatexbase": engineByPackage = .lualatex
                    case "fontspec", "unicode-math": engineByPackage = engineByPackage ?? .xelatex
                    default: break
                    }
                }
            default: break
            }
        }
    }
}
