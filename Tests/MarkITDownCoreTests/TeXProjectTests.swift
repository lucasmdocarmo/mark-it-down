import Foundation
import Testing
@testable import MarkITDownCore

private let article = #"\documentclass{article}"#

/// A folder of sources, each under its name relative to it.
private struct Sources {
    let temporary: TemporaryFolder
    var url: URL { temporary.url }

    init(_ files: [String: String]) throws {
        temporary = try TemporaryFolder()
        for (name, text) in files {
            let file = url.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    func id(_ name: String) -> FileID { FileID(url.appending(path: name)) }

    func main(of name: String, in folder: String = "", chosen: String? = nil, texts: [String: String] = [:]) -> TeXMain {
        var finder = TeXFinder(home: URL(filePath: "/var/empty"))
        let texts = Dictionary(uniqueKeysWithValues: texts.map { (id($0.key), Data($0.value.utf8)) })
        return finder.main(of: id(name), in: folder.isEmpty ? url : url.appending(path: folder),
                           chosen: chosen.map(id), texts: texts)
    }
}

private func source(_ text: String) -> TeXSource { TeXSource(Data(text.utf8)) }

// MARK: - One source

@Test func aCommentedDocumentClassIsNone() {
    #expect(!source(#"% \documentclass{article}"#).isMain)
    #expect(source(#"\%\documentclass{article}"#).isMain)
    #expect(!source(#"\\% \documentclass{article}"#).isMain)
    #expect(!source(#"\verb|\documentclass| \verb*+%+"#).isMain)
    #expect(source(#"\verb|%| \documentclass{article}"#).isMain)
    #expect(!source("\\begin{lstlisting}\n\\documentclass{article}\n\\input{a}\n\\end{lstlisting}").isMain)
    #expect(!source(#"\documentclassic"#).isMain)
    #expect(!source(String(repeating: " ", count: 1 << 20) + article).isMain)
}

@Test func magicCommentsAreReadFromTheFirstLines() {
    let read = source("\u{FEFF}% !TEX root = ../main.tex \r\n%!tex TS-program = XeLaTeX\n")
    #expect(read.root == "../main.tex" && read.program == .xelatex)
    #expect(source("% !TeX program = lualatex").program == .lualatex)
    #expect(source(String(repeating: "\n", count: 20) + "% !TeX root = a.tex").root == nil)
    #expect(source("% !TeX program = troff").program == nil)
}

@Test func includesAreReadAsWritten() {
    let read = source(#"""
        \input{a} \include { b/c } \subfile{d.tex} \input e.tex
        \import{f/}{g} \subimport*{h}{i} % \input{no}
        \includegraphics{no} \includeonly{no} \input{"j k"}
        """#)
    #expect(read.includes == ["a", "b/c", "d.tex", "e.tex", "f/g", "h/i", "j k"])
}

@Test func packagesThatNeedAnEngineNameIt() {
    #expect(source(#"\usepackage[no-math]{ amsmath, fontspec }"#).engineByPackage == .xelatex)
    #expect(source(#"\RequirePackage{unicode-math}"#).engineByPackage == .xelatex)
    #expect(source(#"\usepackage{fontspec}\usepackage{luacode}"#).engineByPackage == .lualatex)
    #expect(source("\\usepackage{amsmath,% for sums\r\n  fontspec% for fonts\r\n}").engineByPackage == .xelatex)
    #expect(source(#"\usepackage{graphicx}"#).engineByPackage == nil)
}

@Test func namesTellSourcesAndParts() {
    #expect(TextKind.isTeX("a.TEX") && TextKind.isTeX("a.ltx") && !TextKind.isTeX("a.sty") && !TextKind.isTeX("tex"))
    #expect(["a.bib", "a.sty", "a.cls", "a.BST"].allSatisfy(TextKind.isTeXPart) && !TextKind.isTeXPart("a.tex"))
}

// MARK: - Finding the main file

@Test func theOwnersChoiceWins() throws {
    let sources = try Sources(["a.tex": "% !TeX root = b.tex\n" + article, "b.tex": article, "c.tex": ""])
    #expect(sources.main(of: "a.tex", chosen: "c.tex") == .found(sources.id("c.tex")))
}

@Test func aChosenFileThatIsGoneIsForgotten() throws {
    let sources = try Sources(["a.tex": article])
    #expect(sources.main(of: "a.tex", chosen: "gone.tex") == .found(sources.id("a.tex")))
}

@Test func aRootLineBeatsTheFileItself() throws {
    let sources = try Sources(["sub/a.tex": "% !TeX root = ../main\n" + article, "main.tex": article,
                               "b.tex": "% !TeX root = gone.tex\n" + article])
    #expect(sources.main(of: "sub/a.tex") == .found(sources.id("main.tex")))
    // One that leads nowhere counts for nothing.
    #expect(sources.main(of: "b.tex") == .found(sources.id("b.tex")))
}

@Test func aRootLineAboveTheFolderIsAskedAbout() throws {
    let sources = try Sources(["sub/a.tex": "% !TeX root = ../main.tex", "main.tex": article])
    #expect(sources.main(of: "sub/a.tex", in: "sub") == .above(sources.id("main.tex")))
}

@Test func aFileWithADocumentClassIsItsOwnMain() throws {
    let sources = try Sources(["main.tex": article + #"\input{a}"#, "a.tex": article])
    #expect(sources.main(of: "a.tex") == .found(sources.id("a.tex")))
}

@Test func theIncluderIsFoundThroughAnotherFile() throws {
    let sources = try Sources(["thesis.tex": article + #"\input{chapters/a}"#, "chapters/a.tex": #"\input{chapters/b}"#,
                               "chapters/b.tex": "", "other.tex": article])
    #expect(sources.main(of: "chapters/b.tex") == .found(sources.id("thesis.tex")))
}

@Test func anIncludeMayCountFromItsOwnFolder() throws {
    let sources = try Sources(["book/main.tex": article + #"\import{parts/}{one}"#,
                               "book/parts/one.tex": #"\subimport{deep/}{two.tex}"#, "book/parts/deep/two.tex": ""])
    #expect(sources.main(of: "book/parts/deep/two.tex") == .found(sources.id("book/main.tex")))
}

@Test func aMainWithItsClassInAnotherFileIsStillFound() throws {
    let sources = try Sources(["main.tex": #"\input{preamble}\input{a}"#, "preamble.tex": article, "a.tex": ""])
    #expect(sources.main(of: "a.tex") == .found(sources.id("main.tex")))
}

@Test func mainTexWinsATie() throws {
    let sources = try Sources(["draft.tex": article + #"\input{a}"#, "main.tex": article + #"\input{a}"#, "a.tex": ""])
    #expect(sources.main(of: "a.tex") == .found(sources.id("main.tex")))
}

@Test func severalAreAskedAbout() throws {
    let sources = try Sources(["y.tex": article + #"\input{a}"#, "x.tex": article + #"\input{a}"#, "a.tex": ""])
    #expect(sources.main(of: "a.tex") == .several([sources.id("x.tex"), sources.id("y.tex")]))
}

@Test func includesInACircleEnd() throws {
    let sources = try Sources(["a.tex": #"\input{b}"#, "b.tex": #"\input{a}\input{b}"#])
    #expect(sources.main(of: "b.tex") == TeXMain.none)
}

@Test func unsavedTextCounts() throws {
    let sources = try Sources(["main.tex": article, "a.tex": ""])
    #expect(sources.main(of: "a.tex") == TeXMain.none)
    #expect(sources.main(of: "a.tex", texts: ["main.tex": article + #"\input{a}"#]) == .found(sources.id("main.tex")))
    #expect(sources.main(of: "a.tex", texts: ["a.tex": article]) == .found(sources.id("a.tex")))
}

@Test func aChangedFileIsReadAgain() throws {
    let sources = try Sources(["main.tex": article, "a.tex": ""])
    var finder = TeXFinder(home: URL(filePath: "/var/empty"))
    let before = finder.main(of: sources.id("a.tex"), in: sources.url, chosen: nil, texts: [:])
    #expect(before == TeXMain.none)
    try Data((article + #"\input{a}"#).utf8).write(to: sources.url.appending(path: "main.tex"))
    let after = finder.main(of: sources.id("a.tex"), in: sources.url, chosen: nil, texts: [:])
    #expect(after == .found(sources.id("main.tex")))
}

@Test func hiddenFoldersModulesAndLinksOutAreNotLookedAt() throws {
    let main = article + #"\input{../a}\input{a}"#
    let sources = try Sources(["p/a.tex": "", "p/.git/main.tex": main, "p/node_modules/main.tex": main,
                               "out/main.tex": article + #"\input{../p/a}"#])
    let link = sources.url.appending(path: "p/linked.tex")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sources.url.appending(path: "out/main.tex"))
    #expect(sources.main(of: "p/a.tex", in: "p") == TeXMain.none)
}

// MARK: - The project

@Test func aFlatFolderIsNeverWalked() throws {
    let sources = try Sources([
        "Documents/thesis/ch/a.tex": "", "Documents/thesis/main.tex": article + #"\input{ch/a}"#,
        "Documents/cv.tex": article + #"\input{thesis/ch/a}"#,
    ])
    for pane in [sources.url, sources.url.appending(path: "Documents")] {
        var finder = TeXFinder(home: sources.url)
        #expect(finder.main(of: sources.id("Documents/thesis/ch/a.tex"), in: pane, chosen: nil, texts: [:])
            == .found(sources.id("Documents/thesis/main.tex")))
    }
}

@Test func aFileDirectlyInAFlatFolderLooksOnlyBesideIt() throws {
    let sources = try Sources([
        "Desktop/a.tex": "", "Desktop/b.tex": article + #"\input{a}"#, "Desktop/sub/main.tex": article + #"\input{../a}"#,
    ])
    for pane in [sources.url, sources.url.appending(path: "Desktop")] {
        var finder = TeXFinder(home: sources.url)
        #expect(finder.main(of: sources.id("Desktop/a.tex"), in: pane, chosen: nil, texts: [:])
            == .found(sources.id("Desktop/b.tex")))
    }
}

private func home() throws -> Sources {
    try Sources(["Desktop/a.tex": "", "Documents/thesis/src/main.tex": "", "Documents/thesis/shared.tex": ""])
}

@Test func theDesktopIsFlat() throws {
    let home = try home()
    let project = TeXProject(main: home.id("Desktop/a.tex"), settings: TeXSettings(), home: home.url)
    #expect(project.isFlat && FileID(project.root) == home.id("Desktop"))
    #expect(project.contains(home.id("Desktop/refs.bib")) && !project.contains(home.id("Desktop/sub/refs.bib")))
}

@Test func aFolderAboveIsARoot() throws {
    let home = try home(), main = home.id("Documents/thesis/src/main.tex")
    let own = TeXProject(main: main, settings: TeXSettings(), home: home.url)
    #expect(!own.isFlat && FileID(own.root) == home.id("Documents/thesis/src"))
    #expect(!own.contains(home.id("Documents/thesis/shared.tex")))
    let above = TeXProject(main: main, settings: TeXSettings(levelsAbove: 1), home: home.url)
    #expect(!above.isFlat && FileID(above.root) == home.id("Documents/thesis"))
    #expect(above.contains(home.id("Documents/thesis/shared.tex")) && above.contains(main))
}

@Test func aFlatRootIsNeverReachedByGoingAbove() throws {
    let home = try home(), main = home.id("Documents/thesis/src/main.tex")
    let project = TeXProject(main: main, settings: TeXSettings(levelsAbove: 9), home: home.url)
    #expect(!project.isFlat && FileID(project.root) == home.id("Documents/thesis"))
    let desk = TeXProject(main: home.id("Desktop/a.tex"), settings: TeXSettings(levelsAbove: 1), home: home.url)
    #expect(desk.isFlat && FileID(desk.root) == home.id("Desktop"))
}
