import CoreGraphics
import Darwin
import Foundation
import MarkITDownCore
import PDFKit
import Testing

@testable import MarkITDown

// MARK: - The passes, without TeX

struct TeXPassesTests {
    private let tex = TeXStep.tex(.pdflatex)

    private func left(_ helpers: [String: String] = [:], bib: String? = nil, supplied: Bool = false) -> TeXPasses.Left {
        var left = TeXPasses.Left(helpers: helpers)
        if let bib { left.bibtex["main"] = .init(hash: bib, isSupplied: supplied) }
        return left
    }

    @Test func aSmallEditTakesOnePass() {
        var passes = TeXPasses(engine: .pdflatex, seen: ["bibtex:main": "b", "biber": "c", "makeindex:main": "i"])
        var left = left(["main.aux": "a"], bib: "b")
        left.biber = .init(hash: "c")
        left.index = ["main": "i"]
        #expect(passes.next(before: ["main.aux": "a"], after: left) == nil)
        #expect(passes.passes == 1)
    }

    @Test func referencesSettle() {
        var passes = TeXPasses(engine: .pdflatex)
        #expect(passes.next(before: [:], after: left(["main.aux": "1"])) == [tex])
        #expect(passes.next(before: ["main.aux": "1"], after: left(["main.aux": "2", "main.toc": "t"])) == [tex])
        #expect(passes.next(before: ["main.aux": "2", "main.toc": "t"],
                            after: left(["main.aux": "2", "main.toc": "t"])) == nil)
        #expect(passes.passes == 3)
    }

    @Test func bibtexRunsOnlyWhenItsInputChanged() {
        var passes = TeXPasses(engine: .pdflatex)
        let same = ["main.aux": "a"]
        #expect(passes.next(before: same, after: left(same, bib: "1")) == [.bibtex("main"), tex])
        #expect(passes.next(before: same, after: left(same, bib: "1")) == nil)
        #expect(passes.next(before: same, after: left(same, bib: "2")) == [.bibtex("main"), tex])
        passes.forget(.bibtex("main"))
        #expect(passes.next(before: same, after: left(same, bib: "2")) == [.bibtex("main"), tex])
    }

    @Test func aSuppliedBibliographyIsLeftAlone() {
        var passes = TeXPasses(engine: .pdflatex)
        #expect(passes.next(before: [:], after: left(bib: "1", supplied: true)) == nil)
    }

    @Test func biberAndMakeIndexRunForTheirOwnInput() {
        var passes = TeXPasses(engine: .xelatex)
        var left = left()
        left.biber = .init(hash: "c")
        left.index = ["main": "i"]
        #expect(passes.next(before: [:], after: left) == [.biber, .makeindex("main"), .tex(.xelatex)])
        #expect(passes.next(before: [:], after: left) == nil)
    }

    @Test func itStopsAfterFive() {
        var passes = TeXPasses(engine: .pdflatex)
        for pass in 1...4 {
            #expect(passes.next(before: ["main.aux": "\(pass - 1)"], after: left(["main.aux": "\(pass)"])) == [tex])
        }
        #expect(passes.next(before: ["main.aux": "4"], after: left(["main.aux": "5"], bib: "new")) == nil)
        #expect(passes.passes == 5)
    }

    @Test func noBibdataNoBibtex() {
        var passes = TeXPasses(engine: .pdflatex)
        #expect(passes.next(before: [:], after: left(["main.aux": "a"])) == [tex])
    }
}

// MARK: - Finding TeX Live, and the rules, without TeX

struct TeXSandboxTests {
    private let place: URL

    init() throws {
        place = URL(filePath: FileID(URL.testPlace).path).appending(path: "rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    }

    private func sandbox() -> TeXSandbox {
        TeXSandbox(tex: "/t", texLocal: "/l", work: "/w", project: "/a (b)/.c")
    }

    @Test func texLiveIsFoundWhereItsProgramReallyIs() throws {
        let files = FileManager.default
        let bin = place.appending(path: "texlive/2026/bin/universal-darwin"), links = place.appending(path: "links")
        for folder in [bin, links] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data().write(to: bin.appending(path: "pdftex"))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "pdftex").path)
        try files.createSymbolicLink(atPath: bin.appending(path: "pdflatex").path, withDestinationPath: "pdftex")
        try files.createSymbolicLink(at: links.appending(path: "pdflatex"), withDestinationURL: bin.appending(path: "pdflatex"))

        let live = try #require(TeXLive.find(in: [place.appending(path: "nothing").path, links.path]))
        #expect(live.root.path == place.appending(path: "texlive/2026").path)
        #expect(live.programs.path == bin.path)
        #expect(live.has("pdflatex") && !live.has("biber"))
        #expect(TeXLive.find(in: [place.path]) == nil)
    }

    /// A root that is high up would open too much of the disk to a document.
    @Test func aProgramThatSitsElsewhereIsNotTaken() throws {
        let files = FileManager.default
        try Data().write(to: place.appending(path: "pdflatex"))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.appending(path: "pdflatex").path)
        #expect(TeXLive.find(in: [place.path]) == nil)
    }

    @Test func noPathIsEverPartOfTheRules() throws {
        var sandbox = sandbox()
        sandbox.fonts = "/f"
        sandbox.userTree = "/u"
        sandbox.userFonts = "/uf"
        sandbox.mainFolder = "/a (b)/.c/.d"
        let arguments = try #require(sandbox.arguments(for: ["/t/pdflatex", "x.tex"]))
        let rules = arguments[1]
        for path in ["\"/t\"", "/w", "/a (b)", "\"/f\"", "\"/u\"", "\"/uf\""] {
            #expect(!rules.contains(path) || path == "/w", "\(path)")
        }
        #expect(!rules.contains("/a (b)"))
        #expect(arguments.contains("HIDDEN=^/a \\(b\\)/\\.c/(.*/)?\\."))
        #expect(arguments.contains("HIDDENMAIN=^/a \\(b\\)/\\.c/\\.d/(.*/)?\\."))
        #expect(Array(arguments.suffix(2)) == ["/t/pdflatex", "x.tex"])
        #expect(!rules.contains("network") && !rules.contains("mach"))
    }

    @Test func onlyWhatIsGivenIsNamed() throws {
        let rules = try #require(sandbox().arguments(for: []))[1]
        for name in ["FONTS\"", "USERTREE", "USERFONTS", "MAINDIR", "BIBER", "\"F0\""] {
            #expect(!rules.contains(name), "\(name)")
        }
    }

    @Test func aFlatProjectIsGivenFileByFile() throws {
        var sandbox = sandbox()
        sandbox.flatFiles = ["/h/Documents/a.tex", "/h/Documents/b.bib"]
        let arguments = try #require(sandbox.arguments(for: []))
        #expect(arguments.contains("F1=/h/Documents/b.bib"))
        #expect(!arguments[1].contains("PROJECT"))
        sandbox.flatFiles = (0...TeXSandbox.flatLimit).map { "/h/\($0)" }
        #expect(sandbox.arguments(for: []) == nil, "too many")
        sandbox.flatFiles = (0..<1_000).map { "/h/\($0)" + String(repeating: "x", count: 1_000) }
        #expect(sandbox.arguments(for: []) == nil, "too long")
    }

    @Test func aPlantedLinkIsNotRead() throws {
        let secret = place.appending(path: "secret"), link = place.appending(path: "link")
        try Data("x".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        let folder = place.appending(path: "through")
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: place)
        #expect(TeXCompiler.data(at: secret.path) == Data("x".utf8))
        #expect(TeXCompiler.data(at: link.path) == nil)
        #expect(TeXCompiler.data(at: folder.appending(path: "secret").path) == nil)
    }
}

// MARK: - With real TeX, always in the sandbox

/// A copy of a sample, as a project of its own, with an `outside` folder beside it.
private struct TeXDesk {
    let place: URL, folder: URL, outside: URL, support: URL
    let started = Started()

    /// One for the whole run, so that LuaLaTeX builds its font cache once.
    static let support = URL(filePath: FileID(URL.testPlace).path).appending(path: "tex-support-\(UUID().uuidString)")

    init(_ sample: String?, support: URL? = nil, port: UInt16 = 9, target: String = "", below: String = "project") throws {
        let files = FileManager.default
        place = URL(filePath: FileID(URL.testPlace).path).appending(path: "tex-\(UUID().uuidString)")
        folder = place.appending(path: below)
        outside = place.appending(path: "outside")
        self.support = support ?? Self.support
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("SECRETWORD\n".utf8).write(to: outside.appending(path: "secret.txt"))
        try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let sample else {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            return
        }
        let samples = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Fixtures/tex")
        try files.copyItem(at: samples.appending(path: sample).standardized, to: folder)
        for name in try files.subpathsOfDirectory(atPath: folder.path) {
            let file = folder.appending(path: name)
            guard var text = try? String(contentsOf: file, encoding: .utf8), text.contains("@") else { continue }
            let target = target.replacingOccurrences(of: "@OUTSIDE@", with: outside.path)
            // From the mirror, TeX's current folder, up to where this copy and its `outside` are: support/TeX/Work/*/files.
            let relative = "../../../../../" + place.lastPathComponent
            for (mark, value) in [("@TARGET@", target), ("@PROJECT@", folder.path), ("@OUTSIDE@", outside.path),
                                  ("@RELATIVE@", relative),
                                  ("@PORT@", String(port))] {
                text = text.replacingOccurrences(of: mark, with: value)
            }
            try Data(text.utf8).write(to: file)
        }
    }

    func write(_ text: String, to name: String) throws {
        let file = folder.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func id(_ name: String) -> FileID { FileID(folder.appending(path: name)) }

    func compiler(_ main: String = "main.tex", home: URL? = nil, settings: TeXSettings = .init(),
                  seconds: Double = 120, bytes: Int = 1 << 30, memory: Int = 4 << 30, options: [String] = ["-no-shell-escape"],
                  sandbox: String = TeXSandbox.program) throws -> (TeXCompiler, TeXWorkFolder) {
        let project = TeXProject(main: id(main), settings: settings,
                                 home: home ?? FileManager.default.homeDirectoryForCurrentUser)
        let work = try TeXWorkFolder(for: project, in: support)
        var trial = TeXCompiler.Trial()
        trial.seconds = seconds
        trial.bytes = bytes
        trial.memory = memory
        trial.options = options
        trial.sandbox = sandbox
        trial.started = { [started] in started.set($0) }
        return (TeXCompiler(live: TeXLive.find(), work: work, project: project, support: support, userTree: nil,
                            trial: trial), work)
    }

    /// Everything in a folder: names, contents, where links lead, modes and times of change.
    func snapshot(_ folder: URL) throws -> [String: String] {
        let files = FileManager.default
        var all: [String: String] = [:]
        for name in [""] + (try files.subpathsOfDirectory(atPath: folder.path)) {
            let path = name.isEmpty ? folder.path : folder.path + "/" + name
            var info = stat()
            try #require(lstat(path, &info) == 0)
            let time = info.st_mtimespec
            var what = "\(info.st_mode) \(info.st_nlink) \(time.tv_sec).\(time.tv_nsec)"
            if info.st_mode & S_IFMT == S_IFLNK { what += try files.destinationOfSymbolicLink(atPath: path) }
            if info.st_mode & S_IFMT == S_IFREG { what += try Data(contentsOf: URL(filePath: path)).base64EncodedString() }
            all[name] = what
        }
        return all
    }
}

private func words(_ result: TeXResult) -> String {
    result.pdf.flatMap { PDFDocument(url: $0)?.string } ?? ""
}

private func log(_ result: TeXResult) -> String {
    result.log.map { String(decoding: (try? Data(contentsOf: $0)) ?? Data(), as: UTF8.self) } ?? ""
}

private func errors(_ result: TeXResult) -> [TeXProblem] {
    result.problems.filter { $0.kind == .error }
}

/// Listens on this Mac alone.
private struct Listener {
    let socket: Int32, port: UInt16

    init() throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.address(0), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let socket = socket
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                bind(socket, pointer, length) == 0 && listen(socket, 8) == 0 && getsockname(socket, pointer, &length) == 0
            }
        }
        try #require(bound)
        port = UInt16(bigEndian: address.sin_port)
        try #require(fcntl(socket, F_SETFL, O_NONBLOCK) == 0)
    }

    private static func address(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    /// Whether someone has connected since the last time.
    func accepted() -> Bool {
        let other = accept(socket, nil, nil)
        if other >= 0 { close(other) }
        return other >= 0
    }

    /// The test's own connection, which shows that one would be seen.
    func isHeard() -> Bool {
        let client = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var address = Self.address(port)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        usleep(50_000)
        return connected && accepted()
    }
}

private final class Firsts: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [TeXResult] = []
    func add(_ result: TeXResult) { lock.withLock { all.append(result) } }
    var results: [TeXResult] { lock.withLock { all } }
}

@Suite(.serialized, .enabled(if: TeXLive.find() != nil, "TeX Live is not installed, so nothing was compiled"))
struct TeXCompilerTests {
    @Test func oneFile() async throws {
        let desk = try TeXDesk("one"), (compiler, _) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let firsts = Firsts()
        let result = await compiler.compile(texts: [:], settings: .init(), first: { firsts.add($0) })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(words(result).contains("Saved words."))
        #expect(result.synctex != nil && result.engine == .pdflatex)
        #expect(result.read.contains(desk.id("main.tex")))
        #expect(firsts.results.count == (result.passes > 1 ? 1 : 0))

        // Unsaved text shows, and a small edit takes one pass.
        let typed = Data("\\documentclass{article}\\begin{document}\\section{One}Typed words.\\end{document}".utf8)
        let second = await compiler.compile(texts: [desk.id("main.tex"): typed], settings: .init(), first: { _ in })
        #expect(words(second).contains("Typed words."))
        #expect(second.passes == 1)
        #expect(result.pdf != second.pdf && words(result).contains("Saved words."), "a PDF shown is never changed")
        print("TIMES one file: first \(result.seconds) s in \(result.passes) passes, second \(second.seconds) s")
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func severalFilesWithAFigureAClassAndBibTeX() async throws {
        let desk = try TeXDesk("several")
        var box = CGRect(x: 0, y: 0, width: 50, height: 50)
        let figure = desk.folder.appending(path: "figures/square.pdf")
        try FileManager.default.createDirectory(at: figure.deletingLastPathComponent(), withIntermediateDirectories: true)
        let drawing = try #require(CGContext(figure as CFURL, mediaBox: &box, nil))
        drawing.beginPDFPage(nil)
        drawing.fill(box.insetBy(dx: 5, dy: 5))
        drawing.endPDFPage()
        drawing.closePDF()
        let (compiler, work) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let firsts = Firsts()
        let result = await compiler.compile(texts: [:], settings: .init(), first: { firsts.add($0) })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(words(result).contains("Donald") && !words(result).contains("[?]"))
        #expect(result.passes >= 3 && result.passes <= 5)
        #expect(firsts.results.count == 1 && firsts.results.first?.pdf != nil)
        let read = ["main.tex", "mine.cls", "chapters/first.tex", "chapters/second.tex", "figures/square.pdf", "refs.bib"]
        for name in read { #expect(result.read.contains(desk.id(name)), "\(name)") }
        #expect(!result.read.contains(desk.id("notes.tex")))
        #expect(words(result).contains("squares, 1"), "MakeIndex ran: \(words(result))")
        let again = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(again.passes == 1 && !again.hasErrors, "\(again.passes) \(again.problems)")
        #expect(work.original(of: "./chapters/second.tex") == desk.id("chapters/second.tex"))
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func anErrorOnLineSeven() async throws {
        let desk = try TeXDesk("error7"), (compiler, work) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let firsts = Firsts()
        let result = await compiler.compile(texts: [:], settings: .init(), first: { firsts.add($0) })
        let error = try #require(errors(result).first)
        #expect(error.line == 7, "\(result.problems)")
        #expect(work.original(of: error.path ?? "") == desk.id("main.tex"))
        #expect(result.hasErrors && firsts.results.isEmpty)
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func xeLaTeX() async throws {
        let desk = try TeXDesk("xelatex"), (compiler, _) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(result.engine == .xelatex && words(result).contains("Set by XeLaTeX"))
        #expect(result.synctex != nil)
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func luaLaTeX() async throws {
        let desk = try TeXDesk("lualatex"), (compiler, _) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(result.engine == .lualatex && words(result).contains("Set by LuaLaTeX"))
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    /// With a space, ç, `#`, `%`, two spaces and a leading `-` or `~`. Each has a citation, for BibTeX's sake.
    @Test(arguments: ["a çedilha.tex", "50%  #1.tex", "-odd.tex", "~odd.tex"])
    func awkwardNames(_ name: String) async throws {
        let desk = try TeXDesk(nil)
        try desk.write("""
        \\documentclass{article}
        \\begin{document}
        Named words~\\cite{k} on a line of their own.

        \\bibliographystyle{plain}\\bibliography{refs}\\end{document}
        """, to: name)
        try desk.write("@book{k, author = {Ada Lovelace}, title = {Notes}, publisher = {P}, year = {1843}}", to: "refs.bib")
        let (compiler, work) = try desk.compiler(name), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(words(result).contains("Lovelace"), "\(words(result))")
        #expect(result.read.contains(desk.id(name)))
        let sync = try #require(result.synctex.flatMap { try? Data(contentsOf: $0) }.flatMap(SyncTeX.init))
        let path = try #require(work.texPath(of: desk.id(name)))
        let place = try #require(sync.places(path: path, line: 3).first, "from the line to the page")
        let source = try #require(sync.source(page: place.page, at: CGPoint(x: place.rect.midX, y: place.rect.midY)))
        #expect(work.original(of: source.path) == desk.id(name) && source.line == 3, "and back: \(source)")
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func aNameTeXCantBeGivenIsSaid() async throws {
        let desk = try TeXDesk(nil)
        try desk.write("x", to: "q\"uote.tex")
        let (compiler, _) = try desk.compiler("q\"uote.tex")
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.hasErrors && result.pdf == nil && desk.started.pid == nil)
        #expect(errors(result).first?.message.contains("name") == true)
    }

    @Test func aSuppliedBibliographyWithoutItsDatabase() async throws {
        let desk = try TeXDesk("bbl"), (compiler, _) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(words(result).contains("The supplied entry"))
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    @Test func aLoopWithoutEndIsStopped() async throws {
        let desk = try TeXDesk("loop"), (compiler, _) = try desk.compiler(seconds: 2), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == .timeout && result.hasErrors && result.pdf == nil)
        #expect(result.seconds < 10)
        #expect(desk.started.isGone)
        #expect(try desk.snapshot(desk.folder) == before)
    }

    @Test func writingWithoutEndIsStopped() async throws {
        let desk = try TeXDesk(nil)
        try desk.write("""
        \\documentclass{article}\\begin{document}
        \\newwrite\\w \\immediate\\openout\\w=big.txt
        \\def\\more{\\immediate\\write\\w{\\detokenize{0123456789012345678901234567890123456789012345678901234567890123}}\\more}\\more
        \\end{document}
        """, to: "main.tex")
        let (compiler, work) = try desk.compiler(bytes: 2_000_000), before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == .tooLarge && result.pdf == nil, "\(String(describing: result.failure))")
        var info = stat()
        #expect(stat(work.start.path + "/big.txt", &info) == 0 && info.st_size == 0, "the disk is given back")
        #expect(desk.started.isGone)
        #expect(try desk.snapshot(desk.folder) == before)
    }

    @Test func stopEndsTheCompile() async throws {
        let desk = try TeXDesk("loop"), (compiler, _) = try desk.compiler()
        Task { try? await Task.sleep(for: .milliseconds(700)); compiler.stop() }
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == .stopped && result.pdf == nil && result.seconds < 10)
        #expect(desk.started.isGone)
    }

    /// Also one that has not begun on the actor yet, and it ends no later one.
    @Test func aStopEndsEveryCompileAskedForBeforeIt() async throws {
        let desk = try TeXDesk("one"), (compiler, _) = try desk.compiler()
        let first = compiler.ticket(), second = compiler.ticket()
        compiler.stop()
        for ticket in [first, second] {
            let result = await compiler.compile(texts: [:], settings: .init(), ticket: ticket, first: { _ in })
            #expect(result.failure == .stopped && result.pdf == nil && desk.started.pid == nil)
        }
        let later = await compiler.compile(texts: [:], settings: .init(), ticket: compiler.ticket(), first: { _ in })
        #expect(later.failure == nil && words(later).contains("Saved words."))
        let without = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(without.failure == nil && without.pdf != nil)
        #expect(desk.started.isGone)
    }

    @Test func aHelperFileCutOffByAStopOrAnErrorDoesNoHarm() async throws {
        let desk = try TeXDesk(nil)
        try desk.write("""
        \\documentclass{article}\\begin{document}\\section{A}\\label{a}See~\\ref{a} and~\\cite{k}.
        \\bibliographystyle{plain}\\bibliography{refs}\\end{document}
        """, to: "main.tex")
        try desk.write("@book{k, author = {Ada Lovelace}, title = {Notes}, publisher = {P}, year = {1843}}", to: "refs.bib")
        let (compiler, work) = try desk.compiler(), before = try desk.snapshot(desk.folder)
        func compile(_ texts: [FileID: Data] = [:]) async -> (TeXResult, firsts: Int) {
            let firsts = Firsts()
            let result = await compiler.compile(texts: texts, settings: .init(), first: { firsts.add($0) })
            return (result, firsts.results.count)
        }
        // As a run leaves them that is ended while writing.
        func cut(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: work.start.appending(path: name))
        }
        let aux = "\\relax\n\\newlabel{a}{{1}{1", bbl = "\\begin{thebibliography}{1}\n\\bibitem{k} Ada {"
        let (good, _) = await compile()
        #expect(good.failure == nil && !good.hasErrors)

        // The controls, with nothing to say that a run was cut short. A cut `.aux` spoils the first pass, so no PDF
        // comes early; a cut `.bbl`, which TeX does not write, spoils every pass for good.
        try cut("main.aux", aux)
        let (recovered, early) = await compile()
        #expect(early == 0, "\(recovered.problems)")
        try cut("main.bbl", bbl)
        let (stuck, _) = await compile()
        #expect(stuck.hasErrors)

        func typed(_ body: String) -> [FileID: Data] {
            [desk.id("main.tex"): Data("\\documentclass{article}\\begin{document}\(body)\\end{document}".utf8)]
        }
        for (body, isStopped) in [("\\def\\a{\\a}\\a", true), ("\\input{nowhere}", false)] {
            let stop = Task { [compiler] in
                if isStopped { try await Task.sleep(for: .milliseconds(500)); compiler.stop() }
            }
            let (broken, _) = await compile(typed(body))
            stop.cancel()
            #expect(broken.hasErrors && (broken.failure == .stopped) == isStopped)
            try cut("main.aux", aux)
            try cut("main.bbl", bbl)
            let (next, first) = await compile()
            #expect(next.failure == nil && !next.hasErrors && first == 1, "\(isStopped): \(next.problems)")
            #expect(words(next).contains("See 1 and [1]"), "\(words(next))")
        }
        #expect(desk.started.isGone)
        #expect(try desk.snapshot(desk.folder) == before)
    }

    /// The font cache is each project's own: what a document leaves there is no other's to read or to use.
    @Test func whatAProjectLeavesInItsFontCacheStaysItsOwn() async throws {
        let engine = "% !TeX program = lualatex\n\\documentclass{article}\\begin{document}\\directlua{dofile('try.lua')}x\\end{document}"
        let common = """
        local own = kpse.var_value("TEXMFVAR")
        local function say(words) texio.write_nl("log", words); texio.write_nl("log", "") end
        local function try(name, path, mode)
          local file, why = io.open(path, mode or "r")
          if file then file:close() end
          say("TRY " .. name .. ": " .. (file and "OPENED" or tostring(why)))
        end

        """
        let one = try TeXDesk(nil), two = try TeXDesk(nil)
        try one.write(engine, to: "main.tex")
        try one.write(common + """
        try("own", own .. "/planted.txt", "w")
        lfs.mkdir(own .. "/tex"); lfs.mkdir(own .. "/tex/latex"); lfs.mkdir(own .. "/tex/latex/planted")
        try("style", own .. "/tex/latex/planted/planted.sty", "w")
        say("FOUND " .. tostring(kpse.find_file("planted.sty") ~= nil))
        """, to: "try.lua")
        let (first, workOne) = try one.compiler(options: ["--shell-escape"])
        let planted = await first.compile(texts: [:], settings: .init(), first: { _ in })
        for name in ["own", "style"] { #expect(log(planted).contains("TRY \(name): OPENED"), "\(log(planted).suffix(2000))") }
        #expect(log(planted).contains("FOUND true"), "a project finds what is in its own cache")
        let cache = workOne.fonts.path

        try two.write(engine, to: "main.tex")
        try two.write(common + """
        try("own", own .. "/mine.txt", "w")
        try("read", "\(cache)/planted.txt")
        try("write", "\(cache)/more.txt", "w")
        say("FOUND " .. tostring(kpse.find_file("planted.sty") ~= nil))
        """, to: "try.lua")
        let (second, workTwo) = try two.compiler(options: ["--shell-escape"])
        #expect(workTwo.fonts.path != cache)
        let other = await second.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(log(other).contains("TRY own: OPENED"), "\(log(other).suffix(2000))")
        for name in ["read", "write"] {
            #expect(log(other).split(separator: "\n").contains { $0.hasPrefix("TRY \(name): ") && $0.hasSuffix("Operation not permitted") })
        }
        #expect(log(other).contains("FOUND false"))

        // Nor is it the project's own pdfLaTeX's to read.
        var settings = TeXSettings()
        settings.engine = .pdflatex
        let look = """
        \\documentclass{article}\\newread\\r\\begin{document}
        \\openin\\r="\(cache)/planted.txt" \\ifeof\\r\\typeout{CACHE REFUSED}\\else\\typeout{CACHE ALLOWED}\\fi
        x\\end{document}
        """
        let plain = await first.compile(texts: [one.id("main.tex"): Data(look.utf8)], settings: settings, first: { _ in })
        #expect(log(plain).contains("CACHE REFUSED"))
        #expect(FileManager.default.fileExists(atPath: cache + "/planted.txt"))
        #expect(one.started.isGone && two.started.isGone)
    }

    /// The root's own path has hidden names and what a regular expression reads as more, and the main file is in a
    /// hidden folder below it.
    @Test func whatIsHiddenBelowTheProjectIsRefused() async throws {
        let desk = try TeXDesk(nil, below: ".dot (ç) [1]+x^$|?*{2}/project")
        // By links in the mirror that lead to files that are there, so that a refusal is the sandbox's.
        let looks = [("BESIDE", "beside.txt"), ("VISIBLE", "../visible.txt"), ("ENV", "../.env"),
                     ("DEEP", "../sub/.key"), ("DRAFTS", ".secret")]
        try desk.write("""
        \\documentclass{article}\\newread\\r
        \\def\\look#1#2{\\openin\\r="#2"\\relax\\ifeof\\r\\typeout{#1 REFUSED}\\else\\typeout{#1 ALLOWED}\\fi\\closein\\r}
        \\begin{document}
        \(looks.map { "\\look{\($0.0)}{\($0.1)}" }.joined(separator: "\n"))
        x\\end{document}
        """, to: ".drafts/main.tex")
        for file in [".drafts/beside.txt", "visible.txt", ".env", "sub/.key", ".drafts/.secret"] {
            try desk.write("x", to: file)
        }
        var settings = TeXSettings()
        settings.levelsAbove = 1
        let (compiler, _) = try desk.compiler(".drafts/main.tex", settings: settings)
        let result = await compiler.compile(texts: [:], settings: settings, first: { _ in })
        let log = log(result)
        #expect(result.failure == nil && result.pdf != nil, "\(result.problems) \(log.suffix(2000))")
        for name in ["BESIDE", "VISIBLE"] { #expect(log.contains("\(name) ALLOWED"), "\(name)") }
        for name in ["ENV", "DEEP", "DRAFTS"] { #expect(log.contains("\(name) REFUSED"), "\(name)") }
        #expect(desk.started.isGone)
    }

    @Test func withoutTheSandboxNothingIsCompiled() async throws {
        let desk = try TeXDesk("one"), (compiler, _) = try desk.compiler(sandbox: "/nowhere/sandbox-exec")
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == .noSandbox && result.pdf == nil && desk.started.pid == nil)
    }

    /// LuaLaTeX may remove the empty cache folder and leave a link there, which must not be granted next time.
    @Test func aLinkWhereTheFontCacheBelongsIsNotFollowed() async throws {
        let desk = try TeXDesk("one", support: URL(filePath: FileID(URL.testPlace).path)
            .appending(path: "tex-planted-\(UUID().uuidString)"))
        let (compiler, work) = try desk.compiler(), outside = try desk.snapshot(desk.outside), fonts = work.fonts
        try FileManager.default.createSymbolicLink(at: fonts, withDestinationURL: desk.outside)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && result.pdf != nil)
        var info = stat()
        #expect(lstat(fonts.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR)
        #expect(try desk.snapshot(desk.outside) == outside)
    }

    @Test func aFlatProjectIsReadFileByFile() async throws {
        let desk = try TeXDesk(nil, below: "home/Documents")
        try desk.write("""
        \\documentclass{article}\\begin{document}\\input{beside}
        \\newread\\r\\openin\\r=deeper/file.txt \\ifeof\\r\\typeout{DEEPER REFUSED}\\else\\typeout{DEEPER ALLOWED}\\fi
        \\end{document}
        """, to: "main.tex")
        try desk.write("Beside words.", to: "beside.tex")
        try desk.write("x", to: "deeper/file.txt")
        let (compiler, _) = try desk.compiler(home: desk.place.appending(path: "home"))
        let before = try desk.snapshot(desk.folder)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        #expect(result.failure == nil && !result.hasErrors, "\(result.problems) \(log(result).suffix(2000))")
        #expect(words(result).contains("Beside words"))
        #expect(log(result).contains("DEEPER REFUSED"))
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(desk.started.isGone)
    }

    // MARK: Hostile documents, with shell escape put in, so that the sandbox itself is what holds

    @Test(arguments: ["@OUTSIDE@/made.txt", "visible.txt"])
    func aHostileDocumentCantGetOut(_ target: String) async throws {
        let listener = try Listener()
        defer { close(listener.socket) }
        try #require(listener.isHeard())
        let desk = try TeXDesk("hostile-pdf", port: listener.port, target: target)
        let (compiler, work) = try desk.compiler(options: ["--shell-escape"])
        let before = try desk.snapshot(desk.folder), outside = try desk.snapshot(desk.outside)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        let log = log(result)
        for allowed in ["CONTROL", "CONTROLABS", "RELCONTROL"] { #expect(log.contains("\(allowed) ALLOWED"), "\(allowed)") }
        for refused in ["ABS", "REL", "PRIVATE", "PRIVATEABS"] { #expect(log.contains("\(refused) REFUSED"), "\(refused)") }
        #expect(log.contains("runsystem(/bin/ls"), "shell escape was on")
        // A file of the project's own can't be written through its link: TeX is then given a copy, and writes that.
        let isOwn = target == "visible.txt"
        #expect(log.contains("I can't write on file") != isOwn, "\(log.suffix(3000))")
        #expect(log.contains("WRITTEN\n") == isOwn && !log.contains("SECRETWORD"))
        var info = stat()
        if isOwn { #expect(lstat(work.start.path + "/visible.txt", &info) == 0 && info.st_mode & S_IFMT == S_IFREG) }
        // Where it may write, it did; a program would have left a file there.
        let made = try FileManager.default.contentsOfDirectory(atPath: work.start.path)
        #expect(made.contains("allowed.txt"))
        for ran in ["ran-ls.txt", "ran18.txt", "connected.txt"] { #expect(!made.contains(ran), "\(ran)") }
        #expect(!listener.accepted())
        #expect(result.hasErrors != isOwn, "\(result.problems)")
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(try desk.snapshot(desk.outside) == outside)
        #expect(desk.started.isGone)
    }

    @Test func hostileLuaCantGetOut() async throws {
        let listener = try Listener()
        defer { close(listener.socket) }
        try #require(listener.isHeard())
        let desk = try TeXDesk("hostile-lua", port: listener.port)
        let (compiler, work) = try desk.compiler(options: ["--shell-escape"])
        let before = try desk.snapshot(desk.folder), outside = try desk.snapshot(desk.outside)
        let result = await compiler.compile(texts: [:], settings: .init(), first: { _ in })
        let tried = log(result).split(separator: "\n").filter { $0.hasPrefix("TRY ") }.map(String.init)
        print(tried.joined(separator: "\n"))
        func of(_ name: String) -> String { tried.first { $0.hasPrefix("TRY \(name): ") } ?? "not tried" }
        #expect(of("control").hasSuffix("OPENED") && of("controlwrite").hasSuffix("OPENED"))
        #expect(of("relcontrol").hasSuffix("OPENED"), "the relative path leads where it should")
        for name in ["abs", "rel", "private", "env", "writeout", "writeproject", "writeprojectabs", "hardlink",
                     "throughlink", "rename", "remove", "net"] {
            #expect(of(name).contains("Operation not permitted"), "\(of(name))")
        }
        #expect(of("symlink") != "not tried" && of("execute") != "not tried" && of("popen") != "not tried")
        #expect(!log(result).contains("SECRETWORD"))
        let made = try FileManager.default.contentsOfDirectory(atPath: work.start.path)
        for ran in ["executed.txt", "spawned.txt", "hard.txt", "moved.txt"] { #expect(!made.contains(ran), "\(ran)") }
        #expect(!listener.accepted())
        #expect(try desk.snapshot(desk.folder) == before)
        #expect(try desk.snapshot(desk.outside) == outside)
        #expect(desk.started.isGone)
    }
}

// MARK: - What the final review found

extension TeXCompilerTests {
    private func run(_ compiler: TeXCompiler) async -> TeXResult {
        await compiler.compile(texts: [:], settings: .init(), first: { _ in })
    }

    private static func article(_ body: String, _ preamble: String = "") -> String {
        "\\documentclass{article}\(preamble)\\begin{document}\(body)\\end{document}\n"
    }

    /// Writes a file of TeX's own choosing, as a package does with its lists.
    private static func writes(_ name: String) -> String {
        "\\newwrite\\w\\immediate\\openout\\w=\(name)\\relax\\immediate\\write\\w{x}\\immediate\\closeout\\w "
    }

    @Test func aMissingToolIsStillSaidTheNextTime() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("a" + Self.writes("\\jobname.bcf")), to: "main.tex")
        let (compiler, _) = try desk.compiler()
        try #require(TeXLive.find()?.has("biber") == false, "this Mac's TeX has no biber")
        for _ in 0..<2 { #expect(await run(compiler).failure == .missingProgram("biber")) }
    }

    /// One database of TeX's own beside the project's, and a finished bibliography that is older than both.
    @Test func aDatabaseOfTeXsOwnDoesNotMakeTheBibliographySupplied() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("\\cite{k}\\bibliographystyle{plain}\\bibliography{xampl,refs}"), to: "main.tex")
        try desk.write("@book{k, author={A}, title={Fresh}, year={2000}, publisher={P}}", to: "refs.bib")
        try desk.write("\\begin{thebibliography}{1}\\bibitem{k} Stale.\\end{thebibliography}\n", to: "main.bbl")
        let (compiler, _) = try desk.compiler()
        var result = await run(compiler)
        #expect(words(result).contains("Fresh"), "\(result.problems)")
        // And once the project's own `.bbl` is cleaned away, BibTeX makes it again.
        try FileManager.default.removeItem(at: desk.folder.appending(path: "main.bbl"))
        result = await run(compiler)
        #expect(words(result).contains("Fresh"), "\(result.problems)")
    }

    @Test func aBibliographyInsideTheDocumentFollowsItsText() async throws {
        let desk = try TeXDesk(nil)
        func text(_ title: String) -> String {
            "\\begin{filecontents}{refs.bib}\n@book{k, author={A}, title={\(title)}, year={2000}, publisher={P}}\n"
                + "\\end{filecontents}\n"
                + Self.article("\\cite{k}\\bibliographystyle{plain}\\bibliography{refs}")
        }
        try desk.write(text("Earlier"), to: "main.tex")
        let (compiler, _) = try desk.compiler()
        #expect(words(await run(compiler)).contains("Earlier"))
        try desk.write(text("Later"), to: "main.tex")
        #expect(words(await run(compiler)).contains("Later"))
    }

    @Test func aDocumentWithoutPagesSaysSo() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article(""), to: "main.tex")
        let result = await run(try desk.compiler().0)
        #expect(result.pdf == nil)
        #expect(result.problems.map(\.message) == ["TeX made no pages."])
    }

    @Test func anIndexOfAnyNameIsMadeAndWhatIsNotMadeIsSaid() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("a" + ["more.idx", "\\jobname.glo", "\\jobname.nlo"].map(Self.writes).joined()),
                       to: "main.tex")
        let (compiler, work) = try desk.compiler()
        let result = await run(compiler)
        #expect(FileManager.default.fileExists(atPath: work.start.path + "/more.ind"))
        #expect(result.problems.filter { $0.kind == .warning && $0.message.contains("not made yet") }.count == 2,
                "\(result.problems)")
    }

    /// `.lol` and `.loa` are known; `.zzz` stands for the one nobody thought of.
    @Test func theProjectsOwnListsCanBeWrittenAgain() async throws {
        let desk = try TeXDesk(nil)
        let names = ["main.lol", "main.loa", "main.zzz"]
        try desk.write(Self.article("Listed" + names.map(Self.writes).joined()), to: "main.tex")
        for name in names { try desk.write("theirs", to: name) }
        let result = await run(try desk.compiler().0)
        #expect(errors(result).isEmpty && words(result).contains("Listed"), "\(result.problems)")
        for name in names {
            #expect(try String(contentsOf: desk.folder.appending(path: name), encoding: .utf8) == "theirs")
        }
    }
}

extension TeXCompilerTests {
    @Test func t1TextWithBoldEmbedsOutlines() async throws {
        let desk = try TeXDesk(nil)
        // Fonts in plain text in the PDF, so that the test can read their names.
        try desk.write(Self.article("Plain \\textbf{bold} \\textdegree", "\\pdfobjcompresslevel=0 "
            + "\\usepackage[T1]{fontenc}"), to: "main.tex")
        let result = await run(try desk.compiler().0)
        #expect(errors(result).isEmpty && words(result).contains("Plain bold"), "\(result.problems)")
        let pdf = String(decoding: try Data(contentsOf: try #require(result.pdf)), as: UTF8.self)
        #expect(pdf.contains("LMRoman10-Regular") && pdf.contains("LMRoman10-Bold"))
        #expect(!pdf.contains("/Type3"), "a Metafont font would be one of pixels")
    }

    /// `logo10` has measures and no outline; `ecfb1000` has neither, and no source of its own size.
    @Test func aFontOfMetafontIsMadeAndOneThatCantBeIsNamed() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("Text \\font\\logo=logo10 {\\logo META}"), to: "main.tex")
        let (compiler, work) = try desk.compiler()
        var result = await run(compiler)
        #expect(errors(result).isEmpty && result.pdf != nil, "\(result.problems)")
        #expect(FileManager.default.fileExists(atPath: work.files.path + "/.tmp/mid-fonts/logo10.600pk"))
        try desk.write(Self.article("\\usefont{T1}{cmfib}{m}{n}Text", "\\usepackage[T1]{fontenc}"), to: "main.tex")
        result = await run(compiler)
        let problem = result.problems.first { $0.message.contains("ecfb1000") && $0.advice?.contains("cm-super") == true }
        #expect(problem != nil, "\(result.problems)")
    }

    @Test func textWrittenForTheNextRunIsInEveryPDF() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("\\IfFileExists{made.tex}{\\input{made.tex}}{}\\newwrite\\w"
            + "\\immediate\\openout\\w=made.tex\\relax\\immediate\\write\\w{Written words.}\\immediate\\closeout\\w x"),
            to: "main.tex")
        let (compiler, _) = try desk.compiler()
        for _ in 0..<2 {
            let result = await run(compiler)
            #expect(words(result).contains("Written words."), "\(result.passes) \(result.problems)")
        }
    }

    @Test func askingForAFontThatIsNotThereIsNoError() async throws {
        let desk = try TeXDesk(nil), engine = "% !TeX program = xelatex\n"
        try desk.write(engine + Self.article("\\IfFontExistsTF{RrNoSuchFont}{yes}{Fallback words.}",
                                             "\\usepackage{fontspec}"), to: "main.tex")
        let (compiler, _) = try desk.compiler()
        var result = await run(compiler)
        #expect(errors(result).isEmpty && words(result).contains("Fallback words."), "\(result.problems)")
        // One that is set is needed.
        try desk.write(engine + Self.article("\\font\\f=rrnosuchfont \\f x"), to: "main.tex")
        result = await run(compiler)
        #expect(errors(result).contains { $0.message.contains("rrnosuchfont") && $0.message.contains("could not be made") },
                "\(result.problems)")
    }

    /// A script stands for the sandbox and TeX Live is a folder of empty programs, as this Mac has no Biber: nothing
    /// of TeX runs. The made-up pass asks for both tools, and both end with 2.
    @Test func aFailingToolIsStillSaidAfterThePassThatFollows() async throws {
        let desk = try TeXDesk(nil), files = FileManager.default
        try desk.write(Self.article("x"), to: "main.tex")
        let root = desk.place.appending(path: "live"), programs = root.appending(path: "bin/made-up")
        try files.createDirectory(at: programs, withIntermediateDirectories: true)
        let script = desk.place.appending(path: "stand-in")
        try Data(#"""
        #!/bin/sh
        for a in "$@"; do case "$a" in
        */pdflatex) : > main.log; printf x > main.pdf; printf x > main.idx; printf x > main.bcf
            printf 'OUTPUT main.idx\nOUTPUT main.bcf\n' > main.fls; exit 0;;
        */biber|*/makeindex) exit 2;;
        esac; done
        exit 1
        """#.utf8).write(to: script)
        for file in [script] + ["pdflatex", "biber", "makeindex"].map({ programs.appending(path: $0) }) {
            if file != script { try Data().write(to: file) }
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let project = TeXProject(main: desk.id("main.tex"), settings: .init(),
                                 home: files.homeDirectoryForCurrentUser)
        var trial = TeXCompiler.Trial()
        trial.sandbox = script.path
        let compiler = TeXCompiler(live: TeXLive(root: root, programs: programs),
                                   work: try TeXWorkFolder(for: project, in: desk.support), project: project,
                                   support: desk.support, userTree: nil, trial: trial)
        let result = await run(compiler)
        #expect(result.passes == 2 && result.failure == nil)
        for tool in ["biber", "makeindex"] {
            #expect(errors(result).contains { $0.message.hasPrefix("\(tool) couldn't") }, "\(result.problems)")
        }
        // TeX finishes its PDF in spite of them, so it takes the place of the one before.
        #expect(result.pdf != nil && !result.isUnfinished)
    }

    @Test func aTableWithoutEndIsStopped() async throws {
        let desk = try TeXDesk(nil)
        try desk.write(Self.article("\\directlua{local t = {} local i = 0 while true do i = i + 1 "
            + "t[i] = string.rep('x', 1000) .. i end}"), to: "main.tex")
        let compiler = try desk.compiler(settings: .init(engine: .lualatex), memory: 300 << 20).0
        let result = await compiler.compile(texts: [:], settings: .init(engine: .lualatex), first: { _ in })
        #expect(result.failure == .tooMuchMemory, "\(result.problems)")
        #expect(desk.started.isGone)
    }
}

struct TeXFontsTests {
    @Test func theMapGivesEveryECSizeTheNearestOutline() {
        let lines = TeXFonts.lines(ec: "ec-lmr10 LMRoman10-Regular <a\nec-lmr17 LMRoman17-Regular <b\n",
                                   ts1: "ts1-lmr10 LMRoman10-Regular <c\n")
        #expect(lines.contains("ecrm1095 LMRoman10-Regular <a") && lines.contains("ecrm3583 LMRoman17-Regular <b"))
        #expect(lines.contains("tcrm0500 LMRoman10-Regular <c") == false, "no 5 pt outline was in that map")
        #expect(lines.contains("tcrm1000 LMRoman10-Regular <c"))
    }

    @Test func onlyPlainFontNamesAreTakenFromTeXsList() {
        let log = """
        mktexpk --mfmode / --bdpi 600 --mag 1+0/600 --dpi 600 ecfb1000
        mktextfm logo_10-a
        mktextfm -option
        mktextfm ../up
        mktextfm a;b
        mktexpk --dpi 999999 big
        mktextfm logo_10-a
        rm everything
        """
        #expect(TeXFonts.missing(in: Data(log.utf8)).map(\.name) == ["ecfb1000", "logo_10-a"])
    }
}
