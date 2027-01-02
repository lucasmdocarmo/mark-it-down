import Testing
@testable import MarkITDownCore

@Test func theLineOfTheCursorCountsUTF16AndEitherLineEnding() {
    // 😀 is two UTF-16 units.
    #expect(SyncTeX.line(at: 0, in: "a\nb") == 0 && SyncTeX.line(at: 2, in: "a\nb") == 1)
    #expect(SyncTeX.line(at: 3, in: "😀\nb") == 1 && SyncTeX.line(at: 2, in: "😀\nb") == 0)
    #expect(SyncTeX.line(at: 6, in: "a\r\nb\r\nc") == 2)
    #expect(SyncTeX.line(at: 99, in: "a\n") == 1 && SyncTeX.line(at: -1, in: "a") == 0)
}

@Test func onlyAPlainPackageNameGoesIntoACommand() {
    func command(_ missing: String) -> String? {
        TeXProblem(kind: .error, message: "", missing: missing).installCommand
    }
    #expect(command("tikz-cd.sty") == "sudo tlmgr install tikz-cd")
    #expect(command("my_2.cls") == "sudo tlmgr install my_2")
    for bad in ["a;rm -rf x.sty", "$(id).sty", "-x.sty", ".sty", "a b.sty", "../a.sty", "é.sty", "a.tex", "minted.sty"] {
        #expect(command(bad) == nil, "\(bad)")
    }
}

@Test func howFarUpAMissingFileIs() {
    func up(_ missing: String?) -> Int { TeXProblem(kind: .error, message: "", missing: missing).foldersUp }
    #expect(up("../a.tex") == 1 && up("../../x/a") == 2 && up("a/../b") == 0 && up("/etc/x") == 0 && up(nil) == 0)
}
