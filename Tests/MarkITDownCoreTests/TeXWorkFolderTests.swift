import Foundation
import Testing
@testable import MarkITDownCore

private var manager: FileManager { .default }

/// A project and an app support folder, in the build's own temporary folder: `temporaryDirectory` ignores TMPDIR.
private final class Desk {
    let url: URL
    var projectURL: URL { url.appending(path: "project") }
    var support: URL { url.appending(path: "support") }

    init(_ files: [String: String]) throws {
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        url = URL(filePath: temporary).appending(path: "TeXWork-\(UUID().uuidString)")
        try manager.createDirectory(at: projectURL, withIntermediateDirectories: true)
        try manager.createDirectory(at: support, withIntermediateDirectories: false)
        for (name, text) in files { try write(name, text) }
    }

    deinit { try? manager.removeItem(at: url) }

    func file(_ name: String) -> URL { projectURL.appending(path: name) }
    func id(_ name: String) -> FileID { FileID(file(name)) }

    func write(_ name: String, _ text: String) throws {
        try manager.createDirectory(at: file(name).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file(name))
    }

    func remove(_ name: String) throws { try manager.removeItem(at: file(name)) }
    func link(_ name: String, to target: String) throws {
        try manager.createSymbolicLink(atPath: file(name).path, withDestinationPath: target)
    }

    func work(main: String = "main.tex", home: URL = URL(filePath: "/var/empty"), levelsAbove: Int = 0)
        throws -> TeXWorkFolder {
        let project = TeXProject(main: id(main), settings: TeXSettings(levelsAbove: levelsAbove), home: home)
        return try TeXWorkFolder(for: project, in: support)
    }

    /// Every item below the project: what it is, its size, time of change and contents.
    func snapshot() throws -> [String: String] {
        var all: [String: String] = [:]
        for name in try manager.subpathsOfDirectory(atPath: projectURL.path) {
            let path = file(name).path
            var info = stat()
            lstat(path, &info)
            let contents = (try? manager.destinationOfSymbolicLink(atPath: path))
                ?? (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            all[name] = "\(info.st_mode) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec) \(contents)"
        }
        return all
    }
}

private extension TeXWorkFolder {
    @discardableResult
    func sync(_ texts: [FileID: Data] = [:], allowsMany: Bool = false) throws -> Synced {
        try sync(texts: texts, allowsMany: allowsMany, isStopped: { false })
    }

    func url(_ name: String) -> URL { files.appending(path: name) }
    /// Where the link at `name` leads; nil when it is no link.
    func target(_ name: String) -> String? { try? manager.destinationOfSymbolicLink(atPath: url(name).path) }
    func text(_ name: String) -> String? { try? String(contentsOf: url(name), encoding: .utf8) }
    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: url(name)) }

    func kind(_ name: String) -> mode_t? {
        var info = stat()
        return lstat(url(name).path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }
}

@Test func filesAreLinkedAndFoldersAreReal() throws {
    let desk = try Desk(["main.tex": "main", "chapters/a.tex": "a"])
    let work = try desk.work()
    let synced = try work.sync()
    #expect(synced.changed == ["main.tex", "chapters/a.tex"] && synced.flatFiles.isEmpty)
    #expect(work.kind("chapters") == S_IFDIR)
    #expect(work.target("main.tex") == desk.id("main.tex").path)
    #expect(work.target("chapters/a.tex") == desk.id("chapters/a.tex").path)
    #expect(work.files.path == FileID(work.files).path && work.start.path == work.files.path)
    #expect(work.mainName == "main.tex")
    #expect(work.files.deletingLastPathComponent().lastPathComponent.count == 16)
    #expect(manager.fileExists(atPath: work.shown.path))
    #expect(try work.sync().changed.isEmpty)

    let above = try desk.work(main: "chapters/a.tex", levelsAbove: 1)
    try above.sync()
    #expect(above.start.path == above.url("chapters").path && above.mainName == "a.tex")
    #expect(above.files != work.files)
}

@Test func unsavedTextIsARealFile() throws {
    let desk = try Desk(["main.tex": "saved"])
    let work = try desk.work()
    try work.sync()
    let synced = try work.sync([desk.id("main.tex"): Data("typed".utf8), desk.id("new.tex"): Data("new".utf8),
                                desk.id("main.aux"): Data("no".utf8), FileID(desk.url.appending(path: "x.tex")): Data()])
    #expect(synced.changed == ["main.tex", "new.tex"])
    #expect(work.kind("main.tex") == S_IFREG && work.text("main.tex") == "typed" && work.text("new.tex") == "new")
    #expect(work.kind("main.aux") == nil && work.kind("x.tex") == nil)
    #expect(try String(contentsOf: desk.file("main.tex"), encoding: .utf8) == "saved")
}

@Test func savingTurnsItIntoALinkAgain() throws {
    let desk = try Desk(["main.tex": "saved"])
    let typed = [desk.id("main.tex"): Data("typed".utf8)]
    let work = try desk.work()
    try work.sync(typed)
    #expect(try work.sync(typed).changed.isEmpty)
    try desk.write("main.tex", "typed")
    #expect(try work.sync().changed == ["main.tex"])
    #expect(work.target("main.tex") == desk.id("main.tex").path)

    // Also when the app was closed in between.
    try work.sync(typed)
    let later = try desk.work()
    try later.sync()
    #expect(later.target("main.tex") == desk.id("main.tex").path)
}

@Test func aFileThatIsGoneLeavesTheMirror() throws {
    let desk = try Desk(["main.tex": "", "old/a.tex": "", "b.tex": "", "data.bbl": "x"])
    let work = try desk.work()
    try work.sync()
    try desk.remove("old")
    try desk.remove("data.bbl")
    #expect(try work.sync().changed == ["old/a.tex", "data.bbl"])
    #expect(work.kind("old") == nil && work.kind("data.bbl") == nil && work.kind("b.tex") == S_IFLNK)

    // On the first sync after a start, only links are known to be the mirror's.
    try work.write("made.log", "made")
    try desk.remove("b.tex")
    try desk.work().sync()
    #expect(work.kind("b.tex") == nil && work.text("made.log") == "made")

    try desk.remove("main.tex")
    #expect(throws: TeXWorkFolder.Failure.mainIsGone) { try work.sync() }
    #expect(work.kind("main.tex") == S_IFLNK)
}

@Test func whatTeXMadeStays() throws {
    let desk = try Desk(["main.tex": "", "ch/a.tex": ""])
    let work = try desk.work()
    try work.sync()
    try work.write("main.aux", "aux")
    try work.write("ch/a.aux", "ch")
    try work.sync()
    #expect(work.text("main.aux") == "aux" && work.text("ch/a.aux") == "ch")

    // The folder is gone from the project, but holds what the mirror didn't make.
    try desk.remove("ch")
    try work.sync()
    #expect(work.kind("ch/a.tex") == nil && work.text("ch/a.aux") == "ch")
    try desk.write("ch", "now a file")
    try work.sync()
    #expect(work.kind("ch") == S_IFDIR && work.text("ch/a.aux") == "ch")
}

@Test func theProjectsBblIsCopiedNotLinked() throws {
    let desk = try Desk(["main.tex": "", "main.bbl": "refs", "sub/x.run.xml": "run", "locked.toc": "toc"])
    chmod(desk.file("locked.toc").path, 0o400)
    let work = try desk.work()
    try work.sync()
    #expect(work.kind("main.bbl") == S_IFREG && work.text("main.bbl") == "refs")
    #expect(work.kind("sub/x.run.xml") == S_IFREG)
    // TeX has to be able to write over it.
    #expect(access(work.url("locked.toc").path, W_OK) == 0)
}

@Test func aCopyTeXWroteOverIsNotCopiedBackUntilTheProjectsChanges() throws {
    let desk = try Desk(["main.tex": "", "main.bbl": "refs"])
    let work = try desk.work()
    try work.sync()
    try work.write("main.bbl", "by BibTeX")
    #expect(try work.sync().changed.isEmpty)
    #expect(work.text("main.bbl") == "by BibTeX")
    #expect(try String(contentsOf: desk.file("main.bbl"), encoding: .utf8) == "refs")
    try desk.write("main.bbl", "new refs")
    #expect(try work.sync().changed == ["main.bbl"])
    #expect(work.text("main.bbl") == "new refs")
}

@Test func theProjectsMainPDFIsNotLinked() throws {
    let desk = try Desk(["src/Main.PDF": "old", "src/main.tex": "", "src/main.aux": "", "src/main.log": "",
                         "src/main.synctex.gz": "", "other.fls": "", "main.pdf": "a figure"])
    let work = try desk.work(main: "src/main.tex", levelsAbove: 1)
    try work.sync([desk.id("src/main.log"): Data("typed".utf8)])
    for name in ["src/Main.PDF", "src/main.aux", "src/main.log", "src/main.synctex.gz", "other.fls"] {
        #expect(work.kind(name) == nil, "\(name)")
    }
    #expect(work.kind("main.pdf") == S_IFLNK)
}

@Test func aFigurePDFIsLinked() throws {
    let desk = try Desk(["main.tex": "", "figures/plot.pdf": "%PDF", ".latexmkrc": ""])
    let work = try desk.work()
    try work.sync()
    #expect(work.kind("figures/plot.pdf") == S_IFLNK && work.kind(".latexmkrc") == S_IFLNK)
}

@Test func hiddenFoldersAndNodeModulesAreLeftOut() throws {
    let desk = try Desk(["main.tex": "", ".git/a.tex": "", "node_modules/b.tex": "", "sub/.cache/c.tex": "",
                         ".tmp": "", ".drafts/d.tex": ""])
    let work = try desk.work()
    try work.sync([desk.id(".git/a.tex"): Data()])
    for name in [".git", "node_modules", "sub/.cache", ".tmp", ".drafts"] { #expect(work.kind(name) == nil, "\(name)") }

    // The way to the main file is always there.
    let above = try desk.work(main: ".drafts/d.tex", levelsAbove: 1)
    try above.sync()
    #expect(above.kind(".drafts/d.tex") == S_IFLNK && above.kind(".git") == nil)
}

@Test func aLinkOutOfTheProjectIsLeftOut() throws {
    let desk = try Desk(["main.tex": "", ".git/secret": ""])
    try Data("secret".utf8).write(to: desk.url.appending(path: "outside.tex"))
    try desk.link("out.tex", to: "../outside.tex")
    try desk.link("up", to: "..")
    try desk.link("self", to: ".")
    try desk.link("hidden", to: ".git/secret")
    try desk.link("nowhere", to: "missing")
    let work = try desk.work()
    try work.sync()
    for name in ["out.tex", "up", "self", "hidden", "nowhere"] { #expect(work.kind(name) == nil, "\(name)") }
}

@Test func aLinkInsideLeadsToTheMirror() throws {
    let desk = try Desk(["main.tex": "", "shared/macros.tex": "saved"])
    try desk.link("macros.tex", to: "shared/macros.tex")
    try desk.link("also", to: desk.file("shared").path)
    let work = try desk.work()
    try work.sync([desk.id("shared/macros.tex"): Data("typed".utf8)])
    #expect(work.target("macros.tex") == work.url("shared/macros.tex").path)
    #expect(work.target("also") == work.url("shared").path)
    #expect(work.text("macros.tex") == "typed" && work.text("also/macros.tex") == "typed")
    #expect(work.original(of: "also/macros.tex") == desk.id("shared/macros.tex"))
    #expect(work.original(of: "macros.tex") == desk.id("shared/macros.tex"))
}

@Test func aFlatRootHasNoSubfolders() throws {
    let desk = try Desk(["Desktop/main.tex": "", "Desktop/refs.bib": "", "Desktop/main.bbl": "", "Desktop/sub/a.tex": ""])
    try desk.link("Desktop/in.tex", to: "refs.bib")
    try desk.link("Desktop/deep.tex", to: "sub/a.tex")
    try desk.link("Desktop/folder", to: "sub")
    let work = try desk.work(main: "Desktop/main.tex", home: desk.projectURL)
    let synced = try work.sync([desk.id("Desktop/sub/a.tex"): Data()])
    for name in ["sub", "folder", "deep.tex"] { #expect(work.kind(name) == nil, "\(name)") }
    #expect(work.kind("in.tex") == S_IFLNK)
    // The sandbox is given these one by one.
    #expect(synced.flatFiles == [desk.id("Desktop/main.tex").path, desk.id("Desktop/refs.bib").path])
}

@Test func moreThan5000FilesNeedConsent() throws {
    let desk = try Desk(["main.tex": "", "a.tex": "", "sub/b.tex": ""])
    let work = try desk.work()
    #expect(work.fileLimit == 5_000)
    work.fileLimit = 2
    #expect(throws: TeXWorkFolder.Failure.tooManyFiles(3)) { try work.sync() }
    #expect(work.kind("main.tex") == nil)
    try work.sync(allowsMany: true)
    #expect(work.kind("sub/b.tex") == S_IFLNK)
}

@Test func stoppingEndsItAndTheNextSyncReportsEverything() throws {
    let desk = try Desk(["main.tex": "", "a.tex": "", "b.tex": ""])
    let work = try desk.work()
    var asked = 0
    #expect(throws: CancellationError.self) {
        try work.sync(texts: [:], allowsMany: false, isStopped: { asked += 1; return work.kind("a.tex") != nil })
    }
    #expect(asked > 0 && work.kind("b.tex") == nil)
    #expect(try work.sync().changed == ["main.tex", "a.tex", "b.tex"])
}

@Test func pathsLeadBack() throws {
    let desk = try Desk(["src/main.tex": "", "src/ça va.tex": "", "shared.tex": "", "src/main.bbl": ""])
    let work = try desk.work(main: "src/main.tex", levelsAbove: 1)
    #expect(work.original(of: "main.tex") == nil && work.mirrored(desk.id("src/main.tex")) == nil)
    try work.sync([desk.id("src/ça va.tex"): Data()])
    try work.write("src/main.aux", "")
    let main = desk.id("src/main.tex")
    #expect(work.original(of: "./main.tex") == main && work.original(of: work.url("src/main.tex").path) == main)
    #expect(work.original(of: "MAIN.tex") == main && work.original(of: main.path) == main)
    #expect(work.original(of: "./ça va.tex") == desk.id("src/ça va.tex"))
    #expect(work.original(of: "../shared.tex") == desk.id("shared.tex"))
    #expect(work.original(of: "main.bbl") == desk.id("src/main.bbl"))
    for path in ["main.aux", "missing.tex", "/usr/share/dict/words", "", ".", "..", "../../owner.json"] {
        #expect(work.original(of: path) == nil, "\(path)")
    }
    #expect(work.mirrored(main)?.path == work.url("src/main.tex").path)
    #expect(work.mirrored(FileID(desk.url.appending(path: "x.tex"))) == nil)
}

@Test func theProjectIsUntouched() throws {
    let desk = try Desk(["main.tex": "m", "main.bbl": "b", "main.aux": "a", "ch/a.tex": "a", "main.pdf": "p"])
    try desk.link("alias.tex", to: "ch/a.tex")
    try desk.link("dir", to: "ch")
    let before = try desk.snapshot()
    let work = try desk.work()
    try work.sync([desk.id("ch/a.tex"): Data("typed".utf8), desk.id("main.bbl"): Data("typed".utf8)])
    try work.sync()
    // What a mirror must survive: its own links standing where it next has to write.
    try work.sync([desk.id("main.tex"): Data("typed".utf8)])
    try desk.work().sync()
    #expect(try desk.snapshot() == before)
}

@Test func aFileWhereAFolderWasAndTheOtherWayRound() throws {
    let desk = try Desk(["main.tex": "", "a/b/c.tex": "", "d": "file"])
    let work = try desk.work()
    try work.sync()
    try desk.remove("a")
    try desk.write("a", "now a file")
    try desk.remove("d")
    try desk.write("d/e.tex", "e")
    try work.sync()
    #expect(work.kind("a") == S_IFLNK && work.kind("d") == S_IFDIR && work.text("d/e.tex") == "e")

    // A folder that becomes a link to another.
    try desk.write("other/e.tex", "other")
    try desk.remove("d")
    try desk.link("d", to: "other")
    try work.sync()
    #expect(work.kind("d") == S_IFLNK && work.text("d/e.tex") == "other")
    try desk.remove("d")
    try desk.write("d/e.tex", "back")
    try work.sync()
    #expect(work.kind("d") == S_IFDIR && work.text("d/e.tex") == "back" && work.text("other/e.tex") == "other")
}

/// Something in the mirror was swapped for a link that leads out of it.
@Test func nothingIsRemovedOrWrittenThroughALink() throws {
    let desk = try Desk(["main.tex": "", "ch/a.tex": "kept"])
    let work = try desk.work()
    try work.sync()
    try manager.removeItem(at: work.url("ch"))
    try manager.createSymbolicLink(at: work.url("ch"), withDestinationURL: desk.file("ch"))
    let before = try desk.snapshot()
    try work.sync([desk.id("ch/a.tex"): Data("typed".utf8)])
    #expect(try desk.snapshot() == before)
    #expect(work.kind("ch") == S_IFDIR && work.text("ch/a.tex") == "typed")

    try manager.removeItem(at: work.files)
    try manager.createSymbolicLink(at: work.files, withDestinationURL: desk.projectURL)
    #expect(throws: TeXWorkFolder.Failure.notOurs) { try work.sync() }
    #expect(throws: TeXWorkFolder.Failure.notOurs) { try desk.work() }
    #expect(try desk.snapshot() == before)
}

@Test func aFolderThatIsNotOursIsRefused() throws {
    let desk = try Desk(["main.tex": ""])
    let place = try desk.work().files.deletingLastPathComponent()
    #expect(try desk.work().files.deletingLastPathComponent() == place)
    let owner = place.appending(path: "owner.json")
    try Data(#"{"root":"/elsewhere","main":"/elsewhere/main.tex"}"#.utf8).write(to: owner)
    #expect(throws: TeXWorkFolder.Failure.notOurs) { try desk.work() }
    try manager.removeItem(at: owner)
    #expect(throws: TeXWorkFolder.Failure.notOurs) { try desk.work() }
}

// MARK: - Names TeX has, and what a run that did not end leaves

@Test func theNameTeXHasForAProjectFileLeadsThereAndBack() throws {
    for main in ["main.tex", "50%  #1.tex", "~odd.tex", "back\\slash.tex"] {
        let desk = try Desk([main: "m", "chapters/one.tex": "1"])
        let work = try desk.work(main: main)
        #expect(work.texPath(of: desk.id(main)) == nil, "before the first sync")
        try work.sync()
        let name = try #require(work.texPath(of: desk.id(main)))
        #expect(work.original(of: name) == desk.id(main), "\(main): \(name)")
        if main == "main.tex" {
            #expect(work.mainAlias == nil && name == work.url(main).path)
        } else {
            let alias = try #require(work.mainAlias, "\(main)")
            #expect(name == work.start.appending(path: alias).path && work.target(alias) == work.url(main).path)
        }
        #expect(work.texPath(of: desk.id("chapters/one.tex")) == work.url("chapters/one.tex").path)
        #expect(work.texPath(of: desk.id("nothing.tex")) == nil)
        // The next sync keeps it.
        try work.sync()
        #expect(work.texPath(of: desk.id(main)) == name)
    }
}

@Test func aNameTheProjectHasIsNotTakenForTheMain() throws {
    let desk = try Desk(["a%b.tex": "m", "mid-main.tex": "the project's"])
    let work = try desk.work(main: "a%b.tex")
    try work.sync()
    #expect(work.mainAlias != "mid-main.tex")
    #expect(work.target("mid-main.tex") == desk.id("mid-main.tex").path)
}

@Test func onlyWhatTeXMadeIsCleared() throws {
    let desk = try Desk(["main.tex": "m", "main.bbl": "the project's", "chapters/one.tex": "1", "fig.pdf": "f"])
    let work = try desk.work(), before = try desk.snapshot()
    try work.sync([desk.id("chapters/one.tex"): Data("typed".utf8)])
    try work.write("main.aux", "cut o")
    try work.write("chapters/one.aux", "cut o")
    try work.write("main.bbl", "made over")
    try work.write(".tmp-not", "made")
    try manager.createDirectory(at: work.url(".tmp"), withIntermediateDirectories: true)
    try work.write(".tmp/kept", "x")
    // A link a document planted, to a folder outside, is not walked into.
    try Data("owner's".utf8).write(to: desk.url.appending(path: "precious.aux"))
    try manager.createSymbolicLink(at: work.url("out"), withDestinationURL: desk.url)

    work.clearMade()

    #expect(work.kind("main.aux") == nil && work.kind("chapters/one.aux") == nil && work.kind(".tmp-not") == nil)
    #expect(work.text("main.bbl") == "made over", "a copy of the project's stays as it is")
    #expect(work.text("chapters/one.tex") == "typed")
    #expect(work.target("fig.pdf") == desk.id("fig.pdf").path)
    #expect(work.text(".tmp/kept") == "x")
    #expect(manager.fileExists(atPath: desk.url.appending(path: "precious.aux").path))
    #expect(try desk.snapshot() == before)
}

@Test func anUnfinishedRunIsRememberedByTheFolder() throws {
    let desk = try Desk(["main.tex": "m"])
    let work = try desk.work()
    #expect(!work.isUnfinished)
    work.isUnfinished = true
    #expect(try desk.work().isUnfinished, "also by the app's next run")
    work.isUnfinished = false
    #expect(!work.isUnfinished)
    // The font cache is the project's own, beside the mirror and not in it.
    #expect(work.fonts.deletingLastPathComponent().path == work.files.deletingLastPathComponent().path)
    #expect(work.fonts.path != work.files.path)
}

@Test func aRunThatDidNotEndHasTheProjectsCopiesMadeAgain() throws {
    let desk = try Desk(["main.tex": "", "main.bbl": "whole", "main.toc": "contents"])
    let work = try desk.work()
    try work.sync()
    try work.write("main.bbl", "cut o")
    try work.sync()
    #expect(work.text("main.bbl") == "cut o", "TeX's own changes stay while runs end")

    work.isUnfinished = true
    try work.sync()
    #expect(work.text("main.bbl") == "whole" && work.text("main.toc") == "contents")
}

/// What TeX made from the document's own text goes, so that it does not win over what the document says now.
@Test func sourcesTeXMadeGoAtTheNextSync() throws {
    let desk = try Desk(["main.tex": "m", "ch/a.tex": "a"])
    let work = try desk.work()
    try work.sync()
    let made = ["refs.bib", "ch/old.tex", "x.sty", "x.ltx", "x.cls", "x.bst"]
    for name in made + ["main.bbl", "fig.pdf"] { try work.write(name, "made") }
    try work.sync()
    for name in made { #expect(work.kind(name) == nil, "\(name)") }
    #expect(work.text("main.bbl") == "made" && work.text("fig.pdf") == "made" && work.text("ch/a.tex") == "a")
}

/// TeX writes the main file's own log; any other is the document's to read.
@Test func aLogTheDocumentListsIsThere() throws {
    let desk = try Desk(["main.tex": "m", "main.log": "own", "run.log": "theirs"])
    let work = try desk.work()
    try work.sync()
    #expect(work.kind("main.log") == nil && work.text("run.log") == "theirs" && work.kind("run.log") == S_IFREG)
}
