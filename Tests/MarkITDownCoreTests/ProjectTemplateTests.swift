import Foundation
import Testing
@testable import MarkITDownCore

@Test func aProjectIsMadeFromItsTemplateAndNeverOverSomething() throws {
    let templates = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Templates").standardized
    let place = URL.testPlace.appending(path: "templates-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    for kind in ["Article", "Report", "Slides", "Letter"] {
        let main = try FileOperations.newProject(in: place, named: kind, from: templates.appending(path: kind))
        #expect(FileManager.default.contentsEqual(atPath: main.deletingLastPathComponent().path,
                                                  andPath: templates.appending(path: kind).path))
    }
    let main = place.appending(path: "Report/main.tex")
    try Data("mine".utf8).write(to: main)
    #expect(throws: FileOperationError.exists("Report")) {
        try FileOperations.newProject(in: place, named: "Report", from: templates.appending(path: "Report"))
    }
    #expect(try String(contentsOf: main, encoding: .utf8) == "mine")
    // A template that is not there leaves nothing behind, and a name is no path.
    for (name, template) in [("new", "None"), ("../out", "Letter")] {
        #expect(throws: (any Error).self) {
            try FileOperations.newProject(in: place, named: name, from: templates.appending(path: template))
        }
    }
    #expect(!FileManager.default.fileExists(atPath: place.appending(path: "new").path))
}
