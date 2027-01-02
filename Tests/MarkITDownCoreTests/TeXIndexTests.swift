import Foundation
import Testing
@testable import MarkITDownCore

private func project(_ main: FileID) -> TeXProject {
    TeXProject(main: main, settings: TeXSettings(), home: URL(filePath: "/Users/nobody"))
}

@Test func theIndexHoldsTheProjectsWords() throws {
    let folder = URL.testPlace.appending(path: "index-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder.appending(path: "ch"), withIntermediateDirectories: true)
    func write(_ name: String, _ text: String) throws -> FileID {
        try Data(text.utf8).write(to: folder.appending(path: name))
        return FileID(folder.appending(path: name))
    }
    let main = try write("main.tex", """
        \\newcommand{\\R}{\\mathbb{R}}
        \\DeclareMathOperator*{\\argmax}{arg\\,max}
        \\def\\half#1{#1/2}
        \\newtheorem{lemma}{Lemma}
        \\section{One \\textbf{bold}\\label{one}} % \\section{no}
        \\verb|\\label{no}|
        \\input{ch/two}
        \\begin{verbatim}
        \\section{no}
        \\end{verbatim}
        after
        \\subsection*{Last}
        \\bibitem{own} text
        """)
    let two = try write("ch/two.tex", "text\r\n\\chapter{Two}\r\n\\input{main}\r\n\\label{two}\r\n")
    _ = try write("refs.bib", """
        @string{x = "y"}
        @comment{ @book{no, title={no}} }
        @article{knuth, author = "Donald {Knuth}", title = {The {\\TeX}book}, year = 1984}
        """)
    _ = try write("plot.png", "")
    _ = try write("main.pdf", "")

    var indexer = TeXIndexer()
    let index = indexer.index(project(main), texts: [:])
    #expect(index.sections.map(\.title) == ["One bold", "Two", "Last"])
    #expect(index.sections.map(\.level) == [3, 2, 4])
    #expect(index.sections.map(\.line) == [4, 1, 11])
    #expect(index.sections.map(\.file) == [main, two, main])
    #expect(index.labels == ["one", "two"])
    #expect(index.cites.map(\.key) == ["own", "knuth"])
    #expect(index.cites.last == TeXIndex.Cite(key: "knuth", title: "The TeXbook", author: "Donald Knuth", year: "1984"))
    #expect(index.macros == ["\\R": "\\mathbb{R}", "\\argmax": "\\operatorname*{arg\\,max}", "\\half": "#1/2"])
    #expect(index.environments == ["lemma"])
    #expect(index.files == ["main.tex", "plot.png", "refs.bib", "ch/two.tex"])
    // Where the cursor is: before the first, in the included file, and behind the include.
    #expect(index.section(at: main, line: 0) == nil)
    #expect(index.section(at: two, line: 0) == 0)
    #expect(index.section(at: two, line: 3) == 1)
    #expect(index.section(at: main, line: 10) == 1)
    #expect(index.section(at: main, line: 11) == 2)

    // What is typed counts over the disk.
    let typed = indexer.index(project(main), texts: [two: Data("\\part{New}".utf8)])
    #expect(typed.sections.map(\.title) == ["One bold", "New", "Last"])
    #expect(!typed.changedWords(since: index).isEmpty)
}

@Test func sourcesThatAreNotUTF8AreReadAsTheEditorReadsThem() throws {
    var indexer = TeXIndexer()
    let file = FileID(URL.testPlace.appending(path: "latin.tex"))
    let text = "\\section{Introdu\u{e7}\u{e3}o}\\label{sec:a\u{e7}}"
    let latin = try #require(text.data(using: .windowsCP1252))
    let wide = Data([0xFF, 0xFE]) + (try #require(text.data(using: .utf16LittleEndian)))
    for data in [latin, wide] {
        let index = indexer.index(alone: file, data: data)
        #expect(index.sections.map(\.title) == ["Introdu\u{e7}\u{e3}o"])
        #expect(index.labels == ["sec:a\u{e7}"])
    }
}

@Test func brokenAndOversizedSourcesAreReadToTheEnd() {
    var indexer = TeXIndexer()
    let file = FileID(URL.testPlace.appending(path: "alone.tex"))
    let text = String(repeating: "{", count: 10_000) + "\\section{" + "\\def\\x{\n\\label{a}\n\\section{"
        + String(repeating: "t", count: 300) + "}\n\\input{other}"
    let index = indexer.index(alone: file, data: Data(text.utf8))
    #expect(index.labels == ["a"])
    #expect(index.sections.map(\.title.count) == [200])
    #expect(TeXIndex.line(of: 4, in: TeXIndex.lineStarts("ab\n😀\nc")) == 1)
    #expect(TeXIndex.line(of: 6, in: TeXIndex.lineStarts("ab\n😀\nc")) == 2)
}
