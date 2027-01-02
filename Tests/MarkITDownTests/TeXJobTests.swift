import Foundation
import MarkITDownCore
import Synchronization
import Testing
@testable import MarkITDown

// A made-up compiler and clock: no TeX runs here.

/// Answers when a test says so.
private final class FakeCompiler: TeXCompiling, @unchecked Sendable {
    enum Answer { case first(TeXResult), done(TeXResult) }

    struct Call {
        let texts: [FileID: Data]
        let settings: TeXSettings
        let keeping: Set<URL>?
        let ticket: Int
        let mayDownload: Bool
        let answer: AsyncStream<Answer>.Continuation
    }

    let project: TeXProject
    @MainActor var calls: [Call] = []
    let line = Mutex<(given: Int, ended: Int)>((0, 0))
    var stops: Int { line.withLock { $0.ended } }

    init(_ project: TeXProject) { self.project = project }

    func ticket() -> TeXCompiler.Ticket {
        line.withLock { line in
            line.given += 1
            return TeXCompiler.Ticket(number: line.given)
        }
    }

    func stop() { line.withLock { $0.ended = $0.given } }

    @MainActor func compile(texts: [FileID: Data], settings: TeXSettings, ticket: TeXCompiler.Ticket?,
                            keeping: Set<URL>?, mayDownload: Bool,
                            first: @Sendable (TeXResult) -> Void) async -> TeXResult {
        let (answers, answer) = AsyncStream.makeStream(of: Answer.self)
        calls.append(Call(texts: texts, settings: settings, keeping: keeping, ticket: ticket?.number ?? 0,
                          mayDownload: mayDownload, answer: answer))
        for await next in answers {
            switch next {
            case .first(let result): first(result)
            case .done(let result): return result
            }
        }
        return TeXResult(engine: .pdflatex, failure: .stopped)
    }
}

/// Time passes only when a test says so.
@MainActor private final class FakeClock {
    var time = Date(timeIntervalSinceReferenceDate: 0)

    var clock: DocumentClock {
        DocumentClock(now: { self.time }, sleep: { seconds in
            let end = self.time + seconds
            while self.time < end { try await Task.sleep(for: .milliseconds(1)) }
        })
    }
}

@MainActor private final class View {}

@MainActor private final class Bench {
    let folder: URL
    let page = FakePage()
    let documents: DocumentController
    let clock = FakeClock()
    let view = View()
    var settings = TeXSettings()
    var compilers: [FakeCompiler] = []
    var told = 0
    private(set) var desk: TeXDesk!

    /// What a later look for TeX Live finds.
    var found: TeXLive?
    /// The owner's answer about Tectonic's downloads.
    var allowed: Bool?

    init(_ files: [String: String] = ["main.tex": "\\documentclass{article}", "ch.tex": "one"]) throws {
        folder = FileID(URL.testPlace).url.appending(path: "TeXJob-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "paper"), withIntermediateDirectories: true)
        documents = DocumentController(recovery: RecoveryStore(directory: folder.appending(path: "recovery")))
        for (name, text) in files { try write(name, text) }
        desk = TeXDesk(
            support: folder.appending(path: "support"), live: nil, userTree: nil, documents: documents,
            settings: { [unowned self] _ in settings }, home: FileID(URL.testPlace).url.appending(path: "home-of-nobody"), clock: clock.clock,
            find: { [unowned self] in found }, mayDownload: { [unowned self] in allowed },
            compiler: { [unowned self] project in
                let made = FakeCompiler(project)
                compilers.append(made)
                return made
            })
        desk.onChange = { [unowned self] _ in told += 1 }
        documents.onEdit = { [unowned self] in desk.edited($0) }
        documents.onSave = { [unowned self] in desk.saved($0) }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appending(path: "paper/" + name))
    }

    func file(_ name: String) -> FileID { FileID(folder.appending(path: "paper/" + name)) }
    var main: FileID { file("main.tex") }
    var root: FileID { FileID(folder.appending(path: "paper")) }

    var calls: [FakeCompiler.Call] { compilers.flatMap(\.calls) }

    func open(_ name: String) async -> FileID {
        await documents.open(file(name), in: page)
        return file(name)
    }

    func until(_ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<1_000 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("it did not happen", sourceLocation: sourceLocation)
        throw CancellationError()
    }

    /// Gives what was started the chance to happen, for what must not.
    func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }

    /// The pause after the last key, over.
    func pass(_ seconds: TimeInterval = 0.31) async throws {
        try await settle()
        clock.time += seconds
        try await settle()
    }

    func result(_ name: String? = nil, read: [String] = ["main.tex", "ch.tex"], errors: Bool = false,
                seconds: Double = 1, missing: [String] = []) -> TeXResult {
        var result = TeXResult(engine: .pdflatex)
        result.pdf = name.map { folder.appending(path: $0 + ".pdf") }
        result.read = Set(read.map(file))
        result.seconds = seconds
        result.problems = (errors ? [TeXProblem(kind: .error, path: nil, line: nil, message: "!", advice: nil,
                                                 missing: nil)] : [])
            + missing.map { TeXProblem(kind: .error, path: nil, line: nil, message: "!", advice: nil, missing: $0) }
        return result
    }

    /// Answers the newest call and waits until the job has taken it.
    func finish(_ result: TeXResult) async throws {
        let before = told
        calls.last!.answer.yield(.done(result))
        try await until { told > before }
        try await settle()
    }

    /// A job whose first compile is over.
    func opened(_ result: TeXResult? = nil) async throws -> TeXJob {
        let job = desk.use(main, by: view)
        try await until { calls.count == 1 }
        try await finish(result ?? self.result("first"))
        return job
    }

    func text(_ call: Int, _ name: String) -> String? {
        calls[call].texts[file(name)].map { String(decoding: $0, as: UTF8.self) }
    }
}

@MainActor @Test func itWaits300msAfterTheLastKey() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    let job = try await bench.opened()
    bench.page.type("a", in: chapter)
    #expect(job.phase == .waiting)
    try await bench.pass(0.2)
    bench.page.type("b", in: chapter)
    try await bench.pass(0.2)
    #expect(bench.calls.count == 1)
    try await bench.pass(0.11)
    try await bench.until { bench.calls.count == 2 }
    #expect(job.phase == .running(since: bench.clock.time))
    #expect(bench.text(1, "ch.tex") == "baone")
    bench.desk.stopAll()
}

@MainActor @Test func typingDuringACompileCausesExactlyOneMoreWithTheNewestText() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    let job = bench.desk.use(bench.main, by: bench.view)
    try await bench.until { bench.calls.count == 1 }
    // What the first compile reads is not known yet.
    bench.page.type("a", in: chapter)
    try await bench.pass()
    bench.page.type("b", in: chapter)
    try await bench.pass()
    #expect(bench.calls.count == 1)
    try await bench.finish(bench.result("first"))
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    #expect(bench.text(1, "ch.tex") == "baone")
    try await bench.finish(bench.result("second"))
    try await bench.pass()
    #expect(bench.calls.count == 2 && job.phase == .idle)

    // The same once it is known.
    bench.page.type("c", in: chapter)
    try await bench.pass()
    bench.page.type("d", in: chapter)
    try await bench.pass()
    bench.page.type("e", in: chapter)
    try await bench.pass()
    try await bench.finish(bench.result("third"))
    try await bench.until { bench.calls.count == 4 }
    try await bench.finish(bench.result("fourth"))
    try await bench.pass()
    #expect(bench.calls.count == 4 && bench.text(3, "ch.tex") == "edcbaone")
}

@MainActor @Test func twoPanesShareOneJob() async throws {
    let bench = try Bench()
    let other = View()
    let job = try await bench.opened()
    #expect(bench.desk.use(bench.main, by: other) === job)
    #expect(bench.calls.count == 1 && bench.compilers.count == 1)
    bench.desk.letGo(bench.view)
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    #expect(bench.compilers[0].stops == 0)
    bench.desk.stopAll()
}

@MainActor @Test func afterASlowCompileOnlySavingCompiles() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    let job = try await bench.opened(bench.result("first", seconds: 3.5))
    bench.page.type("a", in: chapter)
    try await bench.pass()
    #expect(bench.calls.count == 1 && job.phase == .idle)
    try await bench.documents.save(chapter)
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    // Typed during the slow one and not saved: it waits for the save.
    bench.page.type("b", in: chapter)
    try await bench.finish(bench.result("second", seconds: 4))
    try await bench.pass()
    #expect(bench.calls.count == 2)
    try await bench.documents.save(chapter)
    try await bench.pass()
    try await bench.until { bench.calls.count == 3 }
    bench.desk.stopAll()
}

@MainActor @Test func onSaveWaitsForTheSave() async throws {
    let bench = try Bench()
    bench.settings.trigger = .onSave
    let chapter = await bench.open("ch.tex")
    _ = try await bench.opened()
    bench.page.type("a", in: chapter)
    try await bench.pass()
    #expect(bench.calls.count == 1)
    try await bench.documents.save(chapter)
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    bench.desk.stopAll()
}

@MainActor @Test func byHandWaitsForTheCommand() async throws {
    let bench = try Bench()
    bench.settings.trigger = .byHand
    let chapter = await bench.open("ch.tex")
    let job = bench.desk.use(bench.main, by: bench.view)
    bench.page.type("a", in: chapter)
    try await bench.documents.save(chapter)
    try bench.write("main.tex", "changed elsewhere")
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    #expect(bench.calls.isEmpty && job.phase == .idle)
    job.compile()
    try await bench.until { bench.calls.count == 1 }
    try await bench.finish(bench.result("first"))
    bench.page.type("b", in: chapter)
    try await bench.documents.save(chapter)
    try await bench.pass()
    #expect(bench.calls.count == 1 && job.phase == .idle)
}

@MainActor @Test func aFileTheLastCompileDidNotReadCausesNone() async throws {
    let bench = try Bench(["main.tex": "", "ch.tex": "", "notes.md": "# Notes"])
    let notes = await bench.open("notes.md")
    let job = try await bench.opened()
    bench.page.type("a", in: notes)
    try await bench.documents.save(notes)
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    #expect(bench.calls.count == 1 && job.phase == .idle)
}

@MainActor @Test func aNewFileInTheProjectDoes() async throws {
    let bench = try Bench(["main.tex": ""])
    _ = try await bench.opened(bench.result("first", read: ["main.tex"], errors: true, missing: ["chapter two"]))
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    #expect(bench.calls.count == 1)
    try bench.write("chapter two.tex", "here")
    bench.desk.filesChanged(below: FileID(URL(filePath: "/")))
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    // One that TeX went on without, saved by the app.
    var result = bench.result("second", read: ["main.tex"])
    result.skipped = ["part.tex"]
    try await bench.finish(result)
    try bench.write("part.tex", "here")
    bench.desk.saved(bench.file("part.tex"))
    try await bench.pass()
    try await bench.until { bench.calls.count == 3 }
    bench.desk.stopAll()
}

@MainActor @Test func aReadFileChangedByAnotherProgramCompilesOnceAndOurOwnSaveDoesNot() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    _ = try await bench.opened()
    bench.page.type("a", in: chapter)
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    try await bench.finish(bench.result("second"))
    try await bench.documents.save(chapter)
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    #expect(bench.calls.count == 2)
    try bench.write("ch.tex", "another program's, longer")
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    try await bench.until { bench.calls.count == 3 }
    try await bench.finish(bench.result("third"))
    bench.desk.filesChanged(below: bench.root)
    try await bench.pass()
    #expect(bench.calls.count == 3)
}

@MainActor @Test func theLastGoodPDFStaysWithErrors() async throws {
    let bench = try Bench()
    let job = try await bench.opened()
    #expect(!job.isOld)
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    try await bench.finish(bench.result("second", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && job.isOld)
    #expect(job.last?.pdf?.lastPathComponent == "second.pdf")
    // What is shown is not to be removed.
    job.compile()
    try await bench.until { bench.calls.count == 3 }
    #expect(Set(bench.calls[2].keeping!.map(\.lastPathComponent)) == ["first.pdf", "second.pdf"])
    // The first pass of the next one is shown at once.
    bench.calls[2].answer.yield(.first(bench.result("early")))
    try await bench.until { job.shown?.pdf?.lastPathComponent == "early.pdf" }
    #expect(!job.isOld && job.phase != .idle)
    try await bench.finish(bench.result("third"))
    #expect(job.shown?.pdf?.lastPathComponent == "third.pdf" && !job.isOld)
}

@MainActor @Test func withNoGoodPDFTheUnfinishedOneShows() async throws {
    let bench = try Bench()
    let job = try await bench.opened(bench.result("first", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && !job.isOld)
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    try await bench.finish(bench.result("second", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "second.pdf" && !job.isOld)
}

@MainActor @Test func stoppingKeepsThePDF() async throws {
    let bench = try Bench()
    let job = try await bench.opened()
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    job.compile()
    job.stop()
    #expect(bench.compilers[0].stops == bench.calls[1].ticket)
    var stopped = TeXResult(engine: .pdflatex)
    stopped.failure = .stopped
    try await bench.finish(stopped)
    try await bench.pass()
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && job.phase == .idle && bench.calls.count == 2)
}

@MainActor @Test func theLastViewGoingEndsTheCompileAndALateAnswerIsDropped() async throws {
    let bench = try Bench()
    let job = bench.desk.use(bench.main, by: bench.view)
    try await bench.until { bench.calls.count == 1 }
    bench.desk.letGo(bench.view)
    #expect(bench.compilers[0].stops == 1)
    let told = bench.told
    bench.calls[0].answer.yield(.first(bench.result("early")))
    bench.calls[0].answer.yield(.done(bench.result("late")))
    try await bench.settle()
    #expect(bench.told == told && job.shown == nil && job.last == nil)
    // Shown again: a new job, with the compiler of before.
    let again = bench.desk.use(bench.main, by: bench.view)
    #expect(again !== job && bench.compilers.count == 1)
    try await bench.until { bench.calls.count == 2 }
    bench.desk.stopAll()
    #expect(bench.compilers[0].stops == 2)
}

@MainActor @Test func changedSettingsCompileAgain() async throws {
    let bench = try Bench()
    _ = try await bench.opened()
    bench.desk.settingsChanged()
    try await bench.settle()
    #expect(bench.calls.count == 1)
    bench.settings.engine = .lualatex
    bench.desk.settingsChanged()
    try await bench.until { bench.calls.count == 2 }
    #expect(bench.calls[1].settings.engine == .lualatex)
    try await bench.finish(bench.result("second"))
    bench.settings.levelsAbove = 1
    bench.desk.settingsChanged()
    try await bench.until { bench.calls.count == 3 }
    #expect(bench.compilers.count == 2 && bench.compilers[1].project.root.lastPathComponent != "paper")
    bench.desk.stopAll()
}

@MainActor @Test func twoProjectsCompileAtATime() async throws {
    let bench = try Bench(["main.tex": "", "b.tex": "", "c.tex": ""])
    let views = [View(), View(), View()]
    let jobs = zip(["main.tex", "b.tex", "c.tex"], views).map { bench.desk.use(bench.file($0), by: $1) }
    try await bench.until { bench.calls.count == 2 }
    try await bench.settle()
    #expect(bench.calls.count == 2 && jobs[2].phase == .waiting)
    bench.calls[0].answer.yield(.done(bench.result("one")))
    try await bench.until { bench.calls.count == 3 }
    bench.desk.stopAll()
}

@MainActor @Test func theFinderSeesWhatIsTypedAndNotSaved() async throws {
    let bench = try Bench(["main.tex": "\\documentclass{article}", "ch.tex": "one"])
    let main = await bench.open("main.tex")
    bench.page.type("\\documentclass{article}\\input{ch}\n%", in: main)
    let found = await bench.desk.project(of: bench.file("ch.tex"), in: bench.root.url)
    #expect(found == .found(main))
}

@Test func onlyFinishedFilesNobodyNamesAreLetGo() throws {
    let folder = URL.testPlace.appending(path: "TeXShown-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["tex-1.pdf", "tex-2.pdf", "tex-2.log", "other.txt"] {
        try Data().write(to: folder.appending(path: name))
    }
    TeXCompiler.letGo(in: folder, allBut: [folder.appending(path: "tex-2.pdf")])
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["other.txt", "tex-2.pdf"])
}

// A first compile has no time yet to be called slow by.
@MainActor @Test func aSaveDuringASlowFirstCompileIsNotForgotten() async throws {
    let bench = try Bench()
    let main = await bench.open("main.tex")
    _ = bench.desk.use(bench.main, by: bench.view)
    try await bench.until { bench.calls.count == 1 }
    bench.page.type("a", in: main)
    try await bench.pass()
    try await bench.documents.save(main)
    try await bench.pass()
    try await bench.finish(bench.result("first", seconds: 4))
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    try await bench.finish(bench.result("second", seconds: 4))
    try await bench.pass()
    #expect(bench.calls.count == 2)
}

@MainActor @Test func anErrorOfTeXPutsBackTheGoodPDFTheCompileBeganWith() async throws {
    let bench = try Bench()
    let job = try await bench.opened()
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    bench.calls[1].answer.yield(.first(bench.result("early")))
    try await bench.until { job.shown?.pdf?.lastPathComponent == "early.pdf" }
    try await bench.finish(bench.result("bad", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && job.isOld)
}

@MainActor @Test func withoutAnEarlierGoodPDFErrorsShowTheNewestOne() async throws {
    let bench = try Bench()
    let job = bench.desk.use(bench.main, by: bench.view)
    try await bench.until { bench.calls.count == 1 }
    bench.calls[0].answer.yield(.first(bench.result("early")))
    try await bench.until { job.shown != nil }
    try await bench.finish(bench.result("whole", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "whole.pdf" && !job.isOld)
}

@MainActor @Test func anErrorOnlyBibTeXReportsDoesNotHoldBackTheNewPDF() async throws {
    let bench = try Bench()
    let job = try await bench.opened()
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    var cited = bench.result("cited", errors: true)
    cited.bibliography = cited.problems
    try await bench.finish(cited)
    #expect(job.shown?.pdf?.lastPathComponent == "cited.pdf" && !job.isOld)
    // And it is a good one, which an error of TeX's puts back.
    job.compile()
    try await bench.until { bench.calls.count == 3 }
    try await bench.finish(bench.result("bad", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "cited.pdf" && job.isOld)
    // One that makes no pages leaves it, and says so.
    job.compile()
    try await bench.until { bench.calls.count == 4 }
    try await bench.finish(bench.result())
    #expect(job.shown?.pdf?.lastPathComponent == "cited.pdf" && job.isOld)
}

@MainActor @Test func thePDFIsBehindWhereTypingWontBringItUpToDate() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    let job = try await bench.opened()
    bench.page.type("a", in: chapter)
    #expect(!job.isBehind)
    try await bench.pass()
    try await bench.until { bench.calls.count == 2 }
    try await bench.finish(bench.result("slow", seconds: 4))
    bench.page.type("b", in: chapter)
    #expect(job.isBehind)
}

/// A job whose second compile has sent its first PDF.
@MainActor private func early(_ bench: Bench, _ first: TeXResult? = nil) async throws -> TeXJob {
    let job = try await bench.opened(first)
    job.compile()
    try await bench.until { bench.calls.count == 2 }
    bench.calls[1].answer.yield(.first(bench.result("early")))
    try await bench.until { job.shown?.pdf?.lastPathComponent == "early.pdf" }
    return job
}

/// The compile that runs ends as stopped.
@MainActor private func stopped(_ bench: Bench) async throws {
    var result = TeXResult(engine: .pdflatex)
    result.failure = .stopped
    bench.calls[1].answer.yield(.done(result))
    try await bench.settle()
}

@MainActor @Test func aFirstPassLeftByStopIsNotTakenAsGood() async throws {
    let bench = try Bench()
    let job = try await early(bench)
    job.stop()
    try await stopped(bench)
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && job.isOld)
    job.compile()
    try await bench.until { bench.calls.count == 3 }
    try await bench.finish(bench.result("bad", errors: true))
    #expect(job.shown?.pdf?.lastPathComponent == "first.pdf" && job.isOld)
}

@MainActor @Test func aFirstPassLeftByAnotherTabIsNotTakenAsGood() async throws {
    let bench = try Bench()
    _ = try await early(bench)
    bench.desk.letGo(bench.view)
    try await stopped(bench)
    let back = bench.desk.use(bench.main, by: bench.view)
    #expect(back.shown?.pdf?.lastPathComponent == "first.pdf" && back.isOld)
    try await bench.until { bench.calls.count == 3 }
    try await bench.finish(bench.result("bad", errors: true))
    #expect(back.shown?.pdf?.lastPathComponent == "first.pdf" && back.isOld)
}

/// With an error at every compile there is no good one to go back to, and each new PDF is the one to show.
@MainActor @Test func withALastingErrorTypingStillReachesThePDF() async throws {
    let bench = try Bench()
    _ = try await early(bench, bench.result("lasting", errors: true))
    bench.desk.letGo(bench.view)
    try await stopped(bench)
    let back = bench.desk.use(bench.main, by: bench.view)
    try await bench.until { bench.calls.count == 3 }
    try await bench.finish(bench.result("typed", errors: true))
    #expect(back.shown?.pdf?.lastPathComponent == "typed.pdf" && !back.isOld)
}

@MainActor @Test func theLastFewProjectsKeepTheirPDF() async throws {
    let bench = try Bench()
    let chapter = await bench.open("ch.tex")
    _ = try await bench.opened()
    bench.desk.letGo(bench.view)
    // Typed while no view shows it.
    bench.page.type("a", in: chapter)
    bench.settings.trigger = .byHand
    let back = bench.desk.use(bench.main, by: bench.view)
    #expect(back.shown?.pdf?.lastPathComponent == "first.pdf" && back.isBehind && bench.calls.count == 1)
    // Four others push it out.
    bench.settings.trigger = .automatic
    bench.desk.letGo(bench.view)
    for number in 1...TeXDesk.mostKept {
        _ = bench.desk.use(bench.file("\(number).tex"), by: bench.view)
        try await bench.until { bench.calls.count == 1 + number }
        try await bench.finish(bench.result("other\(number)"))
        bench.desk.letGo(bench.view)
    }
    bench.settings.trigger = .byHand
    #expect(bench.desk.use(bench.main, by: bench.view).shown == nil)
    bench.desk.stopAll()
}

@MainActor @Test func theAnswerAboutDownloadsReachesTheCompiler() async throws {
    let bench = try Bench()
    var asks = bench.result(read: [])
    asks.failure = .needsConsent
    _ = try await bench.opened(asks)
    bench.allowed = true
    bench.desk.settingsChanged()
    try await bench.until { bench.calls.count == 2 }
    #expect(bench.calls.map(\.mayDownload) == [false, true])
    // Taken back while it runs: that compile is stopped, and the next one may not download.
    bench.allowed = false
    bench.desk.settingsChanged()
    #expect(bench.compilers[0].stops > 0)
    var stopped = bench.result(read: [])
    stopped.failure = .stopped
    try await bench.finish(stopped)
    try await bench.until { bench.calls.count == 3 }
    #expect(bench.calls[2].mayDownload == false)
    bench.desk.stopAll()
}

@MainActor @Test func aTeXLiveInstalledSinceIsFound() async throws {
    let bench = try Bench()
    var none = bench.result(read: [])
    none.failure = .noTeXLive
    let job = try await bench.opened(none)
    bench.desk.lookForTeXLive()
    #expect(bench.compilers.count == 1)
    bench.found = TeXLive(root: bench.folder, programs: bench.folder)
    bench.desk.lookForTeXLive()
    try await bench.until { bench.compilers.count == 2 && bench.calls.count == 2 }
    try await bench.finish(bench.result("first"))
    #expect(job.shown != nil)
}
