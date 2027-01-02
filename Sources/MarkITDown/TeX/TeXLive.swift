import Foundation
import MarkITDownCore

/// The TeX Live on this Mac.
struct TeXLive: Equatable, Sendable {
    let root: URL, programs: URL                      // <root>/bin/<system>

    static let places = ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin"]

    static func find(in places: [String] = TeXLive.places) -> TeXLive? {
        let home = FileID(FileManager.default.homeDirectoryForCurrentUser)
        for place in places {
            // The real file says where the installation is; what is beside the link does not.
            guard let real = realpath(place + "/pdflatex", nil) else { continue }
            defer { free(real) }
            let programs = (String(cString: real) as NSString).deletingLastPathComponent
            let bin = (programs as NSString).deletingLastPathComponent
            let root = (bin as NSString).deletingLastPathComponent
            // The whole of the root may be read by a document, so one that is high up or holds the home folder
            // is not taken for an installation.
            guard (bin as NSString).lastPathComponent == "bin", (root as NSString).pathComponents.count > 3,
                  FileID(URL(filePath: root)) != home, !home.isBelow(FileID(URL(filePath: root))),
                  FileManager.default.isExecutableFile(atPath: programs + "/pdflatex") else { continue }
            return TeXLive(root: URL(filePath: root, directoryHint: .isDirectory),
                           programs: URL(filePath: programs, directoryHint: .isDirectory))
        }
        return nil
    }

    func has(_ program: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: programs.appending(path: program).path)
    }
}
