import Foundation
import Testing
@testable import MarkITDownCore

// The fixtures are what BasicTeX wrote for the samples in Fixtures/tex/src, with the folder renamed to /Users/me/work.
func texFixture(_ name: String) throws -> Data {
    try Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fixtures/tex/\(name)"))
}

private func problems(_ name: String) throws -> [TeXProblem] { TeXLog.problems(in: try texFixture(name)) }
private func problems(text: String) -> [TeXProblem] { TeXLog.problems(in: Data(text.utf8)) }

@Test func anErrorHasItsFileAndLine() throws {
    let all = try problems("errors.log")
    let first = try #require(all.first { $0.path == "./ch/a.tex" })
    #expect(first.kind == .error && first.line == 12)
    #expect(first.message == #"Undefined control sequence. l.12 Before \foo"#)
    #expect(first.advice?.contains("does not know") == true)
    // Names with spaces, accents, # and a leading dash.
    #expect(all.contains { $0.path == "./ch/odd é #1 name.tex" && $0.line == 3 })
    #expect(all.contains { $0.path == "./-dash.tex" && $0.line == 2 })
    #expect(all.contains { $0.path == "./errors.tex" && $0.line == 7 && $0.message.hasPrefix("Missing $ inserted.") })
    #expect(all.contains { $0.message.hasPrefix("LaTeX Error: Unicode character α (U+03B1) not set up for use with LaTeX.")
        && $0.line == 10 && $0.advice?.contains("XeLaTeX") == true })
    #expect(all.contains { $0.line == 13 && $0.message.contains("ended by") && $0.advice?.contains("not closed") == true })
    #expect(!all.contains { $0.message.contains("Emergency stop") || $0.message.contains("Fatal error") })
}

@Test func aMissingPackageIsNamed() throws {
    let all = try problems("missing.log")
    let only = try #require(all.first)
    #expect(all.count == 1)
    #expect(only.kind == .error && only.missing == "siunitx.sty")
    #expect(only.path == "./missing.tex" && only.line == 3)
    #expect(only.advice?.contains("sudo tlmgr install siunitx") == true)
}

@Test func aMissingFileOutsideIsSaid() throws {
    let all = try problems("errors.log")
    let outside = try #require(all.first { $0.missing == "../shared/x.tex" })
    #expect(outside.path == "./errors.tex" && outside.line == 14)
    #expect(outside.advice?.contains("outside") == true)
    #expect(all.contains { $0.missing == "nofigure.png" && $0.kind == .error && $0.line == 9 })
    let eps = try #require(all.first { $0.missing == "pic.eps" })
    #expect(eps.line == 8 && eps.advice?.contains(".eps") == true)
    #expect(all.contains { $0.kind == .warning && $0.message.hasPrefix("runsystem(repstopdf") })
}

@Test func aWarningKnowsItsFile() throws {
    let all = try problems("warnings.log")
    let gone = try #require(all.first { $0.message.contains("Reference `gone'") })
    #expect(gone.kind == .warning && gone.path == "./ch/warn.tex" && gone.line == 4)
    #expect(all.contains { $0.message.hasPrefix("LaTeX Font Warning: Font shape `OT1/zzz/m/n' undefined using")
        && $0.path == "./ch/warn.tex" && $0.line == 7 })
    let glyph = try #require(all.first { $0.message.hasPrefix("Missing character:") })
    #expect(glyph.path == "./ch/warn.tex" && glyph.advice?.contains("XeLaTeX") == true)
    let shell = try #require(all.first { $0.message.hasPrefix("runsystem(ls)") })
    #expect(shell.path == "./warnings.tex" && shell.advice?.contains("another program") == true)
}

@Test func anUndefinedReferenceHasItsLine() throws {
    let all = try problems("warnings.log")
    let reference = try #require(all.first { $0.message.contains("Reference `nowhere'") })
    #expect(reference.path == "./warnings.tex" && reference.line == 5 && reference.advice?.contains(#"\label"#) == true)
    let citation = try #require(all.first { $0.message.contains("Citation `nokey'") })
    #expect(citation.line == 5 && citation.advice?.contains(".bib") == true)
}

@Test func aPackageWarningOnSeveralLinesIsOne() throws {
    let all = try problems("warnings.log").filter { $0.message.contains(#"removing `\alpha'"#) }
    #expect(all.map(\.message) == [
        #"Package hyperref Warning: Token not allowed in a PDF string (Unicode): removing `\alpha' on input line 4."#,
    ])
    #expect(all.first?.line == 4 && all.first?.path == "./warnings.tex")
}

@Test func overfullBoxesAreLayout() throws {
    let boxes = try problems("warnings.log").filter { $0.kind == .layout }
    #expect(boxes.map(\.line) == [1, 3])
    // Their dumps have a lone parenthesis, which must not move what follows to another file.
    #expect(boxes.allSatisfy { $0.path == "./ch/warn.tex" })
    #expect(boxes.first?.message == #"Overfull \hbox (176.0282pt too wide) detected at line 1"#)
    let ranged = problems(text: "(./a.tex\nUnderfull \\hbox (badness 10000) in paragraph at lines 10--12\n []\n\n)")
    #expect(ranged.first?.line == 10)
}

@Test func theSameIsSaidOnce() {
    let once = "(./a.tex\n./a.tex:3: Undefined control sequence.\nl.3 \\x\n\n"
    #expect(problems(text: once + once).count == 1)
    let many = (1...300).map { "LaTeX Warning: Reference `r\($0)' on page 1 undefined on input line \($0).\n\n" }.joined()
    let errors = (1...300).map { "./a.tex:\($0): Bad.\n" }.joined()
    let all = problems(text: many + errors)
    #expect(all.filter { $0.kind == .warning }.count == 200 && all.filter { $0.kind == .error }.count == 200)
}

@Test func badBytesDoNotStopIt() {
    var log = Data("(./caf".utf8)
    log.append(0xE9)
    log.append(contentsOf: Data(".tex\n./caf".utf8))
    log.append(0xE9)
    log.append(contentsOf: Data(".tex:2: Bad \u{1}".utf8))
    log.append(contentsOf: [0xFF, 0x00, 0x0A])
    log.append(contentsOf: Data("LaTeX Warning: x on input line 99999999999999999999999999.\n".utf8))
    let all = TeXLog.problems(in: log)
    #expect(all.count == 2 && all.first?.path == "./café.tex" && all.first?.line == 2)
    // Nothing here is a log, and nothing here ends it.
    _ = TeXLog.problems(in: Data(repeating: UInt8(ascii: "("), count: 100_000) + Data(repeating: UInt8(ascii: ")"), count: 100_000))
    _ = TeXLog.bibliography(in: Data([0xFF, 0x0A, 0x2D, 0x2D, 0x2D]))
}

@Test func aLogCutShortIsRead() throws {
    let log = try texFixture("errors.log")
    for length in stride(from: 0, through: log.count, by: 97) {
        _ = TeXLog.problems(in: log.prefix(length))
    }
    let cut = problems(text: "(./a.tex\n./a.tex:3: Undefined control sequence.")
    #expect(cut.first?.line == 3)
    // A slice that doesn't begin at 0.
    #expect(!TeXLog.problems(in: log.dropFirst(500)).isEmpty)
}

@Test func rerunWarningsAreLeftOut() throws {
    let text = """
    LaTeX Warning: Label(s) may have changed. Rerun to get cross-references right.

    Package rerunfilecheck Warning: File `a.out' has changed.
    (rerunfilecheck)                Rerun to get outlines right

    Package longtable Warning: Table widths have changed. Rerun LaTeX.

    LaTeX Warning: There were undefined references.

    LaTeX Warning: There were multiply-defined labels.

    """
    #expect(problems(text: text).isEmpty)
    #expect(!(try problems("warnings.log")).contains { $0.message.contains("There were") })
}

@Test func filesAreListed() throws {
    let files = TeXLog.files(in: try texFixture("errors.fls"))
    #expect(files.read.contains("ch/a.tex") && files.read.contains("ch/odd é #1 name.tex") && files.read.contains("-dash.tex"))
    #expect(files.written.contains("errors.log") && !files.written.contains("errors.tex"))
    #expect(!files.read.contains { $0.hasPrefix("./") })
    let none = TeXLog.files(in: Data("PWD /x\nINPUT \nOUTPUT".utf8))
    #expect(none.read.isEmpty && none.written.isEmpty)
}

@Test func bibtexErrorsAreRead() throws {
    let all = TeXLog.bibliography(in: try texFixture("bib.blg"))
    let database = try #require(all.first { $0.missing == "nowhere.bib" })
    #expect(database.kind == .error && database.path == nil)
    #expect(all.contains { $0.kind == .error && $0.path == "refs.bib" && $0.line == 3
        && $0.message == "I was expecting a `,' or a `}'" })
    #expect(all.contains { $0.kind == .error && $0.path == "refs.bib" && $0.line == 4 && $0.message == "Repeated entry" })
    #expect(all.contains { $0.kind == .warning && $0.message.contains("\"absent\"") && $0.advice?.contains(".bib") == true })
    #expect(all.contains { $0.kind == .warning && $0.message == "empty journal in nojournal" })
    #expect(all.count == 7)
    let located = TeXLog.bibliography(in: Data("Warning--string name \"x\" is undefined\n--line 5 of file a.bib\n".utf8))
    #expect(located.first?.path == "a.bib" && located.first?.line == 5)
}

/// `\include` of a file that isn't there is no error, and only the log says so.
@Test func aFileTeXWentOnWithoutIsNamed() {
    let log = "(./main.tex\nNo file chapter two.tex.\nNo file main.aux.\nNo file main.bbl.\n"
    #expect(TeXLog.skipped(in: Data(log.utf8)) == ["chapter two.tex"])
}
