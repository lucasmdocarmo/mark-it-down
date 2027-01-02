import Foundation

extension URL {
    /// For files a test makes. `temporaryDirectory` ignores TMPDIR, with which scripts/dev.sh keeps them inside the project.
    static let testPlace = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
        ?? temporaryDirectory
}
