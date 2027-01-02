import Darwin
import Foundation
import MarkITDownCore

/// The fonts TeX would have a shell script make, which the sandbox refuses.
///
/// The EC and TC fonts of `\usepackage[T1]{fontenc}` get the outlines of Latin Modern, with their own widths, when
/// there is no cm-super. Any other is made with Metafont, in a folder of the mirror that no sync touches.
enum TeXFonts {
    static func folder(in work: String) -> URL {
        URL(filePath: work, directoryHint: .isDirectory).appending(path: ".tmp/mid-fonts", directoryHint: .isDirectory)
    }

    /// The Latin Modern font for each family of the standard `t1cm*.fd` and `ts1cm*.fd` files, and the sizes it is
    /// drawn for. Those without a fitting one are left to Metafont.
    private static let outlines: [(family: String, base: String, sizes: [Int])] = [
        ("rm", "lmr", [5, 6, 7, 8, 9, 10, 12, 17]), ("sl", "lmro", [8, 9, 10, 12, 17]),
        ("ti", "lmri", [7, 8, 9, 10, 12]), ("cc", "lmcsc", [10]), ("bx", "lmbx", [5, 6, 7, 8, 9, 10, 12]),
        ("rb", "lmb", [10]), ("bi", "lmbxi", [10]), ("bl", "lmbxo", [10]), ("ui", "lmu", [10]),
        ("sc", "lmcsco", [10]), ("ss", "lmss", [8, 9, 10, 12, 17]), ("si", "lmsso", [8, 9, 10, 12, 17]),
        ("sx", "lmssbx", [10]), ("so", "lmssbo", [10]), ("ssdc", "lmssdc", [10]), ("ssdo", "lmssdo", [10]),
        ("tt", "lmtt", [8, 9, 10, 12]), ("st", "lmtto", [10]), ("it", "lmtti", [10]), ("tc", "lmtcsc", [10]),
        ("vt", "lmvtt", [10]), ("dh", "lmdunh", [10]),
    ]
    /// The EC sizes, in hundredths of a point.
    private static let sizes = [500, 600, 700, 800, 900, 1000, 1095, 1200, 1440, 1728, 2074, 2488, 2986, 3583]

    /// Map lines under the EC and TC names, made from Latin Modern's own maps.
    static func lines(ec: String, ts1: String) -> [String] {
        var found: [String] = []
        for (prefix, coding, map) in [("ec", "ec-", ec), ("tc", "ts1-", ts1)] {
            var known: [Substring: Substring] = [:]
            for line in map.split(whereSeparator: \.isNewline) where line.hasPrefix(coding) {
                guard let space = line.firstIndex(where: \.isWhitespace) else { continue }
                known[line[..<space].dropFirst(coding.count)] = line[space...]
            }
            for outline in outlines {
                for size in sizes {
                    let design = outline.sizes.min { abs($0 * 100 - size) < abs($1 * 100 - size) }!
                    guard let rest = known["\(outline.base)\(design)"] else { continue }
                    found.append(prefix + outline.family + String(format: "%04d", size) + rest)
                }
            }
        }
        return found
    }

    /// Puts TeX's own font map with those lines into `folder`, which the caller has made; without need of them,
    /// none. False when the folder can't be written.
    static func writeMap(live: TeXLive, in folder: URL) -> Bool {
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        // A document may have left something under the name: it goes, and is not written through.
        unlinkat(parent, "pdftex.map", 0)
        func text(_ path: String) -> String? { try? String(contentsOf: live.root.appending(path: path), encoding: .utf8) }
        guard let base = text("texmf-var/fonts/map/pdftex/updmap/pdftex.map"),
              !base.hasPrefix("ecrm1000 "), !base.contains("\necrm1000 "),   // cm-super is there
              let ec = text("texmf-dist/fonts/map/dvips/lm/lm-ec.map"),
              let ts1 = text("texmf-dist/fonts/map/dvips/lm/lm-ts1.map") else { return true }
        let map = base + "\n" + lines(ec: ec, ts1: ts1).joined(separator: "\n") + "\n"
        let file = openat(parent, "pdftex.map", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        return (try? FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: Data(map.utf8))) != nil
    }

    /// The fonts a run listed in `missfont.log`. The document can write that file, so a name is letters, digits,
    /// `-` and `_` and no option, and the size a number within bounds.
    static func missing(in log: Data) -> [(name: String, dpi: Int)] {
        var found: [(String, Int)] = []
        for line in String(decoding: log.prefix(1 << 16), as: UTF8.self).split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.first == "mktexpk" || words.first == "mktextfm", let last = words.last,
                  last.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9_-]{0,63}/#) != nil else { continue }
            let dpi = words.firstIndex(of: "--dpi").flatMap { Int(words[$0 + 1]) } ?? 600
            guard (50...7200).contains(dpi), !found.contains(where: { $0.0 == last }) else { continue }
            found.append((String(last), dpi))
        }
        return found
    }

    static func problem(unmade name: String) -> TeXProblem {
        // cm-super brings these as outlines.
        let isEC = name.hasPrefix("ec") || name.hasPrefix("tc")
        return TeXProblem(kind: .error, message: "The font \(name) is not there, and it could not be made.",
                          advice: isEC ? "Install it in Terminal: sudo tlmgr install cm-super" : nil)
    }
}
