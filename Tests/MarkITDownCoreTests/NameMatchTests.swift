import Testing
@testable import MarkITDownCore

/// The name with its marked letters in brackets, then the folder's.
private func marked(_ query: String, _ name: String, in folder: String = "") -> String {
    let marks = NameMatch.marks(query, name: name, folder: folder)
    func show(_ text: String, _ marks: Set<Int>) -> String {
        text.enumerated().map { marks.contains($0.offset) ? "[\($0.element)]" : String($0.element) }.joined()
            .replacing("][", with: "")
    }
    return show(name, marks.name) + (folder.isEmpty ? "" : " " + show(folder, marks.folder))
}

@Test(arguments: [
    ("read", "README.md", "[READ]ME.md"),
    ("gs", "getting-started.md", "[g]etting-[s]tarted.md"),
    ("start", "sat-started.md", "sat-[start]ed.md"),
    ("oe", "ÖSE.md", "[Ö]S[E].md"),
    ("ss", "Straße.md", "Stra[ß]e.md"),
    ("fb", "FooBar.md", "[F]oo[B]ar.md"),
    ("xyz", "README.md", "README.md"),
    ("  ", "README.md", "README.md"),
])
func lettersThatWereFoundAreMarked(query: String, name: String, expected: String) {
    #expect(marked(query, name) == expected)
}

@Test func theFolderIsMarkedOnlyWhenTheNameIsNotEnough() {
    #expect(marked("setup", "setup.md", in: "setup") == "[setup].md setup")
    #expect(marked("guides/set", "setup.md", in: "docs/guides") == "[set]up.md docs/[guides]")
}
