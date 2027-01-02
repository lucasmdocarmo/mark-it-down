import Foundation
import Testing

@testable import MarkITDownCore

struct TectonicLogTests {
    private func sample(_ name: String) throws -> Data {
        try Data(contentsOf: URL(filePath: #filePath).appending(path: "../../../Fixtures/tex/tectonic/\(name)").standardized)
    }

    @Test func errorsHaveTheFileAndLineThatTectonicPrints() throws {
        let problems = TeXLog.tectonic(output: try sample("err.out"), log: try sample("err.log"))
        let errors = problems.filter { $0.kind == .error }
        #expect(errors.map(\.message) == ["Undefined control sequence"])
        #expect(errors.first?.path == "err.tex" && errors.first?.line == 7)
    }

    @Test func aMissingPackageIsNamedWithoutATlmgrLine() throws {
        var errors = TeXLog.tectonic(output: try sample("miss.out"), log: try sample("miss.log"))
            .filter { $0.kind == .error }
        #expect(errors.map(\.missing) == ["siunitx.sty"] && errors.first?.line == 3)
        errors[0].isTectonic = true
        #expect(errors[0].installCommand == nil)
    }

    @Test func aFontThatIsNotThereIsNamedWithoutATlmgrLine() throws {
        let problems = TeXLog.tectonic(output: try sample("font.out"), log: Data())
        let names = Set(problems.compactMap(\.missing))
        #expect(names.isSuperset(of: ["lmroman8-regular", "lmroman6-regular", "cmr8", "cmsy6"]))
        #expect(!problems.contains { $0.advice?.contains("tlmgr") == true })
        let quoted = TeXLog.tectonic(output: Data(
            "error: a.tex:3: Font TU/x/m/n/8=\"Some Font:mapping=tex-text;\" at 8.0pt not loadable: no".utf8), log: Data())
        #expect(quoted.first?.missing == "Some Font")
    }

    @Test func gzipOpensAWholeFileAndNoOther() {
        // "hello hello hello\n" as gzip made it, with a name in the header.
        let good = Data(base64Encoded: "H4sICAAAAAAC/2hlbGxvAMtIzcnJV8hAkFwAO3yK3xIAAAA=")!
        #expect(Gzip.inflate(good, limit: 100) == Data("hello hello hello\n".utf8))
        #expect(Gzip.inflate(good.dropLast(3), limit: 100) == nil)
        #expect(Gzip.inflate(good.prefix(22), limit: 100) == nil)
        var wrong = good
        wrong[wrong.count - 6] ^= 1
        #expect(Gzip.inflate(wrong, limit: 100) == nil)
        #expect(Gzip.inflate(good, limit: 17) == nil)
    }
}
