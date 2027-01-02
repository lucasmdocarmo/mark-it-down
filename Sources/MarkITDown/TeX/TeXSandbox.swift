import Foundation

/// What TeX may do. It is a programming language that can read and write files, so anything not named here is
/// refused. The rules are TAO's `paper.sb` (MIT, see NOTICES.txt) with what this app needs on top.
///
/// No path is ever part of the rules' text: each goes in with `-D`. All of them are real paths.
struct TeXSandbox: Sendable {
    var tex: String, texLocal: String, work: String, project: String
    /// Read and written by LuaLaTeX alone. Each project has its own cache, and nothing else reads what a
    /// document may have left there.
    var fonts: String?
    var userTree: String?, userFonts: String?
    /// Of a flat project, whose folder is never opened as a whole: the files the mirror links to.
    var flatFiles: [String]?
    /// Set when the main file is in a hidden folder below the project's root: that folder.
    var mainFolder: String?
    /// For biber alone, which unpacks itself and runs what it unpacked.
    var biber: String?

    /// Set for Tectonic, one program that starts no other. `tex` and `texLocal` are then not used, and it has
    /// rules of its own in their place.
    struct Alone: Sendable { var program: String, cache: String, downloads: Bool }
    var alone: Alone?

    static let program = "/usr/bin/sandbox-exec"
    static let flatLimit = 2_000
    /// What a program can be started with, less room for the environment.
    static let argumentLimit = 900_000

    private static let base = """
    (version 1)
    (deny default)
    (allow process-exec (subpath (param "TEX")))
    (allow process-fork)
    (allow process-info* (target self))
    (allow signal (target self))
    (allow sysctl-read)
    (allow file-read-metadata)
    (allow file-read* (literal "/") (subpath "/System") (subpath "/usr/lib") (subpath "/usr/share") (subpath "/Library/Fonts"))
    (allow file-read* (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random") (literal "/dev/dtracehelper"))
    (allow file-read* (subpath (param "TEX")) (subpath (param "TEXLOCAL")))

    """

    private static let aloneBase = """
    (version 1)
    (deny default)
    (allow process-exec (literal (param "BIN")))
    (allow process-info* (target self))
    (allow signal (target self))
    (allow sysctl-read)
    (allow file-read-metadata)
    (allow file-read* (literal "/") (subpath "/System") (subpath "/usr/lib") (subpath "/usr/share") (subpath "/Library/Fonts"))
    (allow file-read* (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random") (literal "/dev/dtracehelper"))
    (allow file-read* (literal (param "BIN")) (subpath (param "CACHE")))
    (allow file-write* (subpath (param "CACHE")))

    """

    /// What a download needs on top: port 443, names looked up, and certificates checked.
    private static let network = """
    (allow network-outbound (remote tcp "*:443") (literal "/private/var/run/mDNSResponder"))
    (allow system-socket)
    (allow mach-lookup (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent") (global-name "com.apple.SystemConfiguration.configd") (global-name "com.apple.SystemConfiguration.DNSConfiguration"))

    """

    /// Nil when there are more files than a program can be started with.
    func arguments(for command: [String]) -> [String]? {
        var rules = Self.base
        var values = [("TEX", tex), ("TEXLOCAL", texLocal), ("WORK", work)]
        if let alone {
            rules = Self.aloneBase + (alone.downloads ? Self.network : "")
            values = [("BIN", alone.program), ("CACHE", alone.cache), ("WORK", work)]
        }
        if let flatFiles {
            guard flatFiles.count <= Self.flatLimit else { return nil }
            for (number, file) in flatFiles.enumerated() {
                rules += "(allow file-read* (literal (param \"F\(number)\")))\n"
                values.append(("F\(number)", file))
            }
        } else {
            // Nothing hidden below the project's own folder, such as `.git` or `.env`: no document needs it.
            rules += """
            (allow file-read* (subpath (param "PROJECT")))
            (deny file-read-data (require-all (subpath (param "PROJECT")) (regex (param "HIDDEN"))))

            """
            values += [("PROJECT", project), ("HIDDEN", Self.hidden(below: project))]
            // Only the very operation that was refused gives it back: `file-read*` would not.
            if let mainFolder {
                rules += """
                (allow file-read-data (subpath (param "MAINDIR")))
                (deny file-read-data (regex (param "HIDDENMAIN")))

                """
                values += [("MAINDIR", mainFolder), ("HIDDENMAIN", Self.hidden(below: mainFolder))]
            }
        }
        if let userTree {
            rules += "(allow file-read* (subpath (param \"USERTREE\")))\n"
            values.append(("USERTREE", userTree))
        }
        if let userFonts {
            rules += "(allow file-read* (subpath (param \"USERFONTS\")))\n"
            values.append(("USERFONTS", userFonts))
        }
        // After the project's rules, so that none of their refusals reaches into the work folder.
        rules += """
        (allow file-read* (subpath (param "WORK")))
        (allow file-write* (subpath (param "WORK")))
        (allow file-write-data (literal "/dev/null") (literal "/dev/dtracehelper"))

        """
        if let fonts {
            rules += "(allow file-read* file-write* (subpath (param \"FONTS\")))\n"
            values.append(("FONTS", fonts))
        }
        if let biber {
            rules += "(allow file-read* file-write* process-exec (subpath (param \"BIBER\")))\n"
            values.append(("BIBER", biber))
        }
        let arguments = ["-p", rules] + values.flatMap { ["-D", "\($0.0)=\($0.1)"] } + command
        // Each takes its bytes, a zero and a pointer.
        guard arguments.reduce(0, { $0 + $1.utf8.count + 9 }) <= Self.argumentLimit else { return nil }
        return arguments
    }

    /// A regular expression for what is below `folder` and has a name starting with a dot in its path from there.
    /// The folder's own path may have such names.
    private static func hidden(below folder: String) -> String {
        var escaped = ""
        for character in folder {
            if "\\^$.|?*+()[]{}".contains(character) { escaped += "\\" }
            escaped.append(character)
        }
        return "^" + escaped + "/(.*/)?\\."
    }
}
