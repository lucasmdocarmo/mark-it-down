import Foundation
import Testing

/// Removes itself with all that is in it.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "MarkITDownTests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String, _ contents: String = "x") throws -> URL {
        let file = url.appending(path: name)
        try Data(contents.utf8).write(to: file)
        return file
    }

    func folder(_ name: String) throws -> URL {
        let folder = url.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func link(_ name: String, to target: URL) throws -> URL {
        let link = url.appending(path: name)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        return link
    }
}

/// Waits for a state that other threads bring about.
@MainActor func until(_ condition: () throws -> Bool, _ place: SourceLocation = #_sourceLocation) async throws {
    for _ in 0..<2000 where try !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(try condition(), sourceLocation: place)
}
