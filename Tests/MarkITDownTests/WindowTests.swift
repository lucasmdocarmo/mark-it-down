import AppKit
import MarkITDownCore
import Testing
import UniformTypeIdentifiers
@testable import MarkITDown

private func opening(_ name: String, executable: Bool = false, hasApp: Bool = true) -> FileOpening {
    .of(name: name, types: [UTType(filenameExtension: (name as NSString).pathExtension)].compactMap(\.self), isAlias: false, isExecutable: executable, hasApp: hasApp)
}

@Test(arguments: [
    "Tool.app", "run.command", "run.tool", "run.sh", "x.scpt", "x.workflow", "x.terminal", "x.jar", "setup.pkg", "setup.mpkg",
    "disk.dmg", "DISK.DMG", "disk.iso", "disk.sparsebundle", "x.mobileconfig", "x.osax", "x.definition", "x.prefPane", "link.webloc", "link.fileloc",
])
func whatCouldRunSomethingIsOnlyShownInTheFinder(name: String) {
    #expect(opening(name) == .showInFinder)
}

@Test func otherFilesOpenInTheirApp() {
    for name in ["paper.pdf", "photo.png", "clip.mp4", "archive.zip", "table.xlsx", "noextension"] {
        #expect(opening(name) == .inDefaultApp, "\(name)")
    }
}

@Test func theExecutableBitAndAMissingAppAreEnoughForTheFinder() {
    #expect(opening("paper.pdf", executable: true) == .showInFinder)
    #expect(opening("data.unknownkind", hasApp: false) == .showInFinder)
}

/// Real aliases, as the Finder makes them. Only the decision is looked at; nothing is opened.
@Test func anAliasIsOnlyShownInTheFinder() throws {
    let folder = URL.temporaryDirectory.appending(path: "mid-window-alias-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder.appending(path: "Tool.app/Contents"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("%PDF-1.4".utf8).write(to: folder.appending(path: "paper.pdf"))
    try Data("echo".utf8).write(to: folder.appending(path: "run.command"))
    for (name, target) in [("app.pdf", "Tool.app"), ("command.pdf", "run.command"), ("plain.pdf", "paper.pdf"), ("notes.md", "paper.pdf")] {
        let bookmark = try folder.appending(path: target).bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: folder.appending(path: name))
        #expect(FileOpening.of(FileID(folder.appending(path: name))) == .showInFinder, "\(name)")
    }
}

@Test func aSavedFrameIsFittedToTheScreensThereAre() {
    let screens = [NSRect(x: 0, y: 0, width: 1440, height: 875), NSRect(x: 1440, y: 200, width: 1000, height: 600)]
    let inside = NSRect(x: 100, y: 100, width: 800, height: 600)
    #expect(inside.fitted(to: screens) == inside)
    // On a screen that is gone.
    #expect(NSRect(x: -3000, y: 5000, width: 800, height: 600).fitted(to: screens) == NSRect(x: 0, y: 275, width: 800, height: 600))
    // Mostly on the second one, and too large for it.
    #expect(NSRect(x: 1500, y: 100, width: 1200, height: 900).fitted(to: screens) == screens[1])
    #expect(inside.fitted(to: []) == inside)
}

@Test func theQuestionNamesOneFileAndListsSeveral() async {
    await MainActor.run {
        let files = ["a.md", "b.md"].map { FileID(URL(filePath: "/nonexistent/notes/\($0)")) }
        let one = UnsavedQuestion(files: [files[0]]).alert(), two = UnsavedQuestion(files: files).alert()
        #expect(one.messageText.contains("a.md") && one.accessoryView == nil)
        #expect(one.buttons.map(\.title) == ["Save", "Cancel", "Don’t Save"])
        let list = (two.accessoryView as? NSScrollView)?.documentView as? NSTextView
        #expect(list?.string == "a.md  notes\nb.md  notes")
    }
    #expect(UnsavedQuestion.answer(to: .alertFirstButtonReturn) == .save)
    #expect(UnsavedQuestion.answer(to: .alertThirdButtonReturn) == .discard)
    for other in [NSApplication.ModalResponse.alertSecondButtonReturn, .cancel, .abort, .stop] {
        #expect(UnsavedQuestion.answer(to: other) == .cancel)
    }
}

@Test func droppedFilesArePlacedAsOneTab() {
    let files = (1...5).map { FileID(URL(filePath: "/nonexistent/\($0).md")) }
    var strip = TabStrip()
    for file in files[0...2] { strip.open(file, permanent: true) }
    strip.pile(file: files[1], onto: strip.items[0].id)
    func layout() -> [[FileID]] { strip.items.map(\.files) }
    // From another window, before the pile.
    strip.place([files[3], files[4]], front: files[4], name: "Both", at: .between(before: strip.items[0].id))
    #expect(Set(layout()[0]) == [files[3], files[4]] && layout()[1] == [files[0], files[1]] && strip.activeFile == files[4])
    #expect(strip.items[0].pileName == "Both")
    // From the folder tree, while it is in a pile here: only that file moves.
    strip.place([files[1]], front: files[1], name: nil, at: .between(before: nil))
    #expect(layout().dropFirst() == [[files[0]], [files[2]], [files[1]]])
    strip.place([files[1]], front: files[1], name: nil, at: .onto(strip.items[2].id))
    #expect(layout().last == [files[2], files[1]] && strip.activeFile == files[1])
}
