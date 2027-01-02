import Foundation
import UniformTypeIdentifiers

/// What a file's Preview is, going by its name.
public enum DocumentKind: Codable, Equatable, Sendable {
    case markdown, plain
    /// The language's name in CodeMirror's list.
    case code(String)
    case svg
    /// The column separator.
    case table(Character)

    // By hand: `Character` is not `Codable`.
    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        let rest = String(value.drop { $0 != ":" }.dropFirst())
        switch value.prefix(while: { $0 != ":" }) {
        case "markdown": self = .markdown
        case "plain": self = .plain
        case "svg": self = .svg
        case "code": self = .code(rest)
        case "table" where rest.count == 1: self = .table(Character(rest))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: value))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .markdown: try container.encode("markdown")
        case .plain: try container.encode("plain")
        case .svg: try container.encode("svg")
        case .code(let language): try container.encode("code:\(language)")
        case .table(let separator): try container.encode("table:\(separator)")
        }
    }
}

public enum TextKind {
    public static func kind(ofName name: String) -> DocumentKind { known(name) ?? .plain }

    /// A source that TeX can be started on, or that it reads as one.
    public static func isTeX(_ name: String) -> Bool { has(["tex", "ltx"], name) }

    /// What a TeX document is made with, besides its sources.
    public static func isTeXPart(_ name: String) -> Bool { has(["bib", "sty", "cls", "bst"], name) }

    private static func has(_ extensions: Set<String>, _ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    public static func isText(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && isText(path: url.path, name: url.lastPathComponent, info: info)
    }

    /// For a caller that already has the file's status, links followed.
    static func isText(path: String, name: String, info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && (isTextByName(name) ?? hasTextContent(path, info)) && !isAlias(path)
    }

    /// Whatever its name says, an alias made by the Finder holds the way to another file, and typing would destroy that.
    /// A symbolic link is not one: here it stands for the file it leads to.
    private static func isAlias(_ path: String) -> Bool {
        var finderInfo = [UInt8](repeating: 0, count: 32)
        // The flags are the ninth and tenth byte, and `kIsAlias` is the highest bit.
        return getxattr(path, "com.apple.FinderInfo", &finderInfo, finderInfo.count, 0, 0) > 8 && finderInfo[8] & 0x80 != 0
    }

    /// Opening a pipe can wait for ever, and reading a cloud file that is not here starts its download.
    static func mayRead(_ info: stat) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    /// Nil when the name does not tell, and the content has to.
    private static func isTextByName(_ name: String) -> Bool? {
        // Our own table first: macOS calls `.ts` a video.
        if known(name) != nil { return true }
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return nil }
        if type.conforms(to: .text) { return true }
        return binaryTypes.contains(where: type.conforms) ? false : nil
    }

    /// Some of these, a PDF for one, can go a long way without a zero byte.
    private static let binaryTypes: [UTType] = [.pdf, .image, .audiovisualContent, .archive, .executable]

    private static func hasTextContent(_ path: String, _ info: stat) -> Bool {
        guard mayRead(info) else { return false }
        // Non-blocking and checked again, in case a pipe has taken the file's place.
        let file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        var now = stat()
        guard fstat(file, &now) == 0, mayRead(now) else { return false }
        var head = [UInt8](repeating: 0, count: 8192)
        var length = 0
        while length < head.count {
            let count = head.withUnsafeMutableBytes { read(file, $0.baseAddress! + length, $0.count - length) }
            if count < 0, errno == EINTR { continue }
            if count < 0 { return false }
            if count == 0 { break }
            length += count
        }
        let start = head[..<length]
        return start.starts(with: [0xFF, 0xFE]) || start.starts(with: [0xFE, 0xFF]) || !start.contains(0)
    }

    private static func known(_ name: String) -> DocumentKind? {
        let name = name.lowercased()
        return names[name] ?? extensions[(name as NSString).pathExtension]
    }

    private static let extensions: [String: DocumentKind] = {
        var table: [String: DocumentKind] = ["svg": .svg, "csv": .table(","), "tsv": .table("\t")]
        for name in ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mdx"] {
            table[name] = .markdown
        }
        for name in ["txt", "text", "log"] { table[name] = .plain }
        let languages = [
            "C": "c h ino", "C++": "cpp c++ cc cxx hpp h++ hh hxx", "C#": "cs", "Objective-C": "m",
            "Objective-C++": "mm", "Swift": "swift", "Java": "java", "Kotlin": "kt kts", "Scala": "scala",
            "Groovy": "groovy gradle", "Go": "go", "Rust": "rs", "D": "d", "Dart": "dart",
            "Python": "py pyw bzl", "Cython": "pyx pxd", "Ruby": "rb", "PHP": "php phtml", "Perl": "pl pm",
            "Lua": "lua", "R": "r", "Julia": "jl", "Haskell": "hs", "Elm": "elm", "Erlang": "erl",
            "Clojure": "clj cljc", "ClojureScript": "cljs", "edn": "edn", "Common Lisp": "lisp cl el",
            "Scheme": "scm ss", "OCaml": "ml mli", "F#": "fs", "Fortran": "f90 f95", "Crystal": "cr",
            "JavaScript": "js mjs cjs", "JSX": "jsx", "TypeScript": "ts mts cts", "TSX": "tsx",
            "Vue": "vue", "HTML": "html htm hbs handlebars", "Jinja": "j2 jinja jinja2", "Liquid": "liquid",
            "Pug": "pug jade", "CSS": "css", "SCSS": "scss", "Sass": "sass", "LESS": "less", "Stylus": "styl",
            "XML": "xml xsl xsd plist entitlements", "JSON": "json map jsonc json5 ipynb", "JSON-LD": "jsonld",
            "YAML": "yaml yml", "TOML": "toml", "Properties files": "ini properties conf cfg env",
            "SQL": "sql", "Shell": "sh bash zsh ksh fish command", "PowerShell": "ps1 psm1 psd1",
            "Dockerfile": "dockerfile", "CMake": "cmake", "ProtoBuf": "proto", "diff": "diff patch",
            "LaTeX": "tex ltx sty cls", "SystemVerilog": "sv svh", "Verilog": "v", "VHDL": "vhd vhdl",
            "WebAssembly": "wat wast",
        ]
        for (language, list) in languages {
            for name in list.split(separator: " ") { table[String(name)] = .code(language) }
        }
        // The page colors BibTeX itself.
        for name in ["bib", "bst"] { table[name] = .code("BibTeX") }
        // Languages CodeMirror has no highlighting for.
        for name in ["mk", "tf", "hcl", "graphql", "gql", "bat", "cmd", "ex", "exs", "zig", "nim"] {
            table[name] = .code(name)
        }
        return table
    }()

    /// Files known by their whole name, in lower case.
    private static let names: [String: DocumentKind] = {
        var table: [String: DocumentKind] = [
            "makefile": .code("Makefile"), "gnumakefile": .code("Makefile"), "dockerfile": .code("Dockerfile"),
            "containerfile": .code("Dockerfile"), "cmakelists.txt": .code("CMake"), "gemfile": .code("Ruby"),
            "rakefile": .code("Ruby"), "podfile": .code("Ruby"), "brewfile": .code("Ruby"),
            "jenkinsfile": .code("Groovy"), ".env": .code("Properties files"),
            ".editorconfig": .code("Properties files"), ".gitconfig": .code("Properties files"),
            ".npmrc": .code("Properties files"), ".bashrc": .code("Shell"), ".bash_profile": .code("Shell"),
            ".profile": .code("Shell"), ".zshrc": .code("Shell"), ".zprofile": .code("Shell"),
            ".zshenv": .code("Shell"),
        ]
        for name in ["license", "licence", "readme", "copying", "notice", "authors", "changelog",
                     "contributing", "codeowners", "procfile", ".gitignore", ".gitattributes",
                     ".gitmodules", ".dockerignore", ".npmignore",
                     // macOS can call `.mod` music.
                     "go.mod"] {
            table[name] = .plain
        }
        return table
    }()
}
