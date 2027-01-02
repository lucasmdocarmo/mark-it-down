import CryptoKit
import Darwin
import Foundation
import MarkITDownCore
import Synchronization

enum TeXStep: Equatable, Sendable {
    case tex(TeXEngine), pdf, bibtex(String), biber, makeindex(String), glossary(String, TeXList)
    /// A font that TeX did not find, made from its Metafont source: the measures and shapes, then the pixels.
    case metafont(String, dpi: Int), pixels(String, dpi: Int)
}

enum TeXFailure: Equatable, Sendable {
    case noTeXLive, noSandbox, timeout, tooLarge, tooMuchMemory, stopped
    /// Tectonic has packages to download: the owner has not agreed, or there is no network.
    case needsConsent, noNetwork, tectonicIsMissing
    /// A main file in a folder such as Downloads with more files beside it than the sandbox can be given.
    case crowdedFolder
    case files(TeXWorkFolder.Failure)
    case missingProgram(String)
}

struct TeXResult: Sendable {
    var pdf: URL?, synctex: URL?                      // in `shown`, never changed afterwards
    var problems: [TeXProblem] = []
    /// Those of `problems` that only BibTeX, Biber or MakeIndex report. TeX finishes its PDF in spite of them.
    var bibliography: [TeXProblem] = []
    /// Biber or MakeIndex failing, until it joins `problems`, which every pass of TeX writes anew.
    var tools: [TeXProblem] = []
    /// Of a compile that went on after it.
    var isFirstPass = false
    var engine: TeXEngine, seconds: Double = 0, passes = 0
    var read: Set<FileID> = []                        // the project's files that were read
    var skipped: [String] = []                        // sources that weren't there, and TeX went on
    var log: URL?
    var failure: TeXFailure?
    var hasErrors: Bool { failure != nil || problems.contains { $0.kind == .error } }
    /// TeX had errors or was ended: such a PDF doesn't take the place of a good one.
    var isUnfinished: Bool { failure != nil || problems.contains { $0.kind == .error && !bibliography.contains($0) } }
}

/// Compiles one project in its work folder, every program shut in the sandbox. The project is only read.
///
/// A document may have written anything in the mirror and the font cache, links that lead out included, so the
/// app reads, writes and removes there only through paths with no link in them.
actor TeXCompiler {
    /// What only the tests change.
    struct Trial: Sendable {
        var seconds = 120.0
        var downloadSeconds = 600.0
        var bytes = 1 << 30
        var memory = 4 << 30
        var options = ["-no-shell-escape"]
        var sandbox = TeXSandbox.program
        var started: @Sendable (pid_t) -> Void = { _ in }
    }

    private let live: TeXLive?
    let work: TeXWorkFolder
    let project: TeXProject
    private let support: URL
    private let userTree: URL?
    let trial: Trial
    let tectonic: Tectonic?, cache: TectonicCache?
    /// Told as Tectonic's starting files come in, the only part of a download that can be counted.
    let progress: @Sendable (Int, Int) -> Void

    private var seen: [String: String] = [:]
    private var isBusy = false
    /// What `shown` must go on holding. Nil: whoever asks does not say, and the newest few stay.
    private var keeping: Set<URL>?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// A place in line for one compile, which a stop ends.
    struct Ticket: Sendable { let number: Int }

    private nonisolated let line = Mutex<(given: Int, ended: Int, running: TeXProcess.Stop?)>((0, 0, nil))

    init(live: TeXLive?, work: TeXWorkFolder, project: TeXProject, support: URL, userTree: URL?,
         tectonic: Tectonic? = nil, cache: TectonicCache? = nil,
         progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }, trial: Trial = Trial()) {
        self.progress = progress
        self.tectonic = tectonic
        self.cache = cache
        self.live = live
        self.work = work
        self.project = project
        self.support = support
        self.userTree = userTree
        self.trial = trial
    }

    /// Taken where a compile is asked for, so that a `stop` ends it even before it has begun here.
    nonisolated func ticket() -> Ticket {
        line.withLock { line in
            line.given += 1
            return Ticket(number: line.given)
        }
    }

    /// `first` gets the PDF of the first pass when more passes follow and it has no errors. Without a ticket, one is
    /// taken here. With `keeping`, whatever else earlier compiles left in `shown` is removed.
    func compile(texts: [FileID: Data], settings: TeXSettings, ticket: Ticket? = nil, keeping: Set<URL>? = nil,
                 mayDownload: Bool = false, first: @Sendable (TeXResult) -> Void) async -> TeXResult {
        let ticket = ticket ?? self.ticket()
        // The work folder takes one compile at a time.
        while isBusy { await withCheckedContinuation { waiting.append($0) } }
        isBusy = true
        defer {
            isBusy = false
            if !waiting.isEmpty { waiting.removeFirst().resume() }
        }
        self.keeping = keeping
        if let keeping { Self.letGo(in: work.shown, allBut: keeping) }
        let stop = TeXProcess.Stop()
        // In one go with the look at what has ended, so that a stop finds the one or the other.
        let isEnded = line.withLock { line in
            line.running = stop
            return ticket.number <= line.ended
        }
        defer { line.withLock { $0.running = nil } }
        if isEnded || Task.isCancelled { stop.stop() }

        let began = ContinuousClock.now
        func seconds() -> Double { (ContinuousClock.now - began) / .seconds(1) }
        var result = TeXResult(engine: Self.engine(chosen: settings.engine, asked: asked(texts), hasLive: live != nil,
                                                   hasTectonic: tectonic != nil))
        if stop.isStopped {
            result.failure = .stopped
            return result
        }
        await withTaskCancellationHandler {
            await make(&result, texts: texts, settings: settings, stop: stop, mayDownload: mayDownload) { early in
                var early = early
                early.seconds = seconds()
                first(early)
            }
        } onCancel: {
            stop.stop()
        }
        result.seconds = seconds()
        return result
    }

    /// Ends the compile that is running and every one whose ticket has been given. A later one runs.
    // Asked here, as the work folder is not to be read while a compile writes it.
    func texPath(of file: FileID) -> String? { work.texPath(of: file) }
    func original(of path: String) -> FileID? { work.original(of: path) }

    nonisolated func stop() {
        line.withLock { line in
            line.ended = line.given
            return line.running
        }?.stop()
    }

    // MARK: - One compile

    /// What the steps of one compile share.
    private struct Job {
        let live: TeXLive
        let engine: TeXEngine
        let stop: TeXProcess.Stop
        let sandbox: TeXSandbox
        let environment: [String: String]
        /// TeX's current folder, and that folder in the project.
        let start: URL, origin: String
        /// The name TeX gives what it makes, and what it is told to compile.
        let name: String, input: [String]
        let fonts: URL
        let deadline: ContinuousClock.Instant
        /// What was on the disk before.
        var baseline = 0
        /// The fonts TeX listed as missing and was tried for, and those that could not be made.
        var tried: Set<String> = [], unmade: Set<String> = []

        var fontFolder: URL { TeXFonts.folder(in: sandbox.work) }

        func file(_ extension: String) -> String { start.path + "/" + name + "." + `extension` }
    }

    /// A document can't ask for Tectonic over a TeX Live that is there: only the owner chooses that.
    static func engine(chosen: TeXEngine?, asked: TeXEngine?, hasLive: Bool, hasTectonic: Bool) -> TeXEngine {
        if let chosen { return chosen }
        if !hasLive, hasTectonic { return .tectonic }
        return asked.flatMap { $0 == .tectonic ? nil : $0 } ?? .pdflatex
    }

    private func asked(_ texts: [FileID: Data]) -> TeXEngine? {
        let text = texts[project.main] ?? (try? Data(contentsOf: project.main.url))
        let source = text.map(TeXSource.init)
        return source?.program ?? source?.engineByPackage
    }

    private func make(_ result: inout TeXResult, texts: [FileID: Data], settings: TeXSettings, stop: TeXProcess.Stop,
                      mayDownload: Bool, first: (TeXResult) -> Void) async {
        let isAlone = result.engine == .tectonic
        if isAlone, tectonic == nil { return result.failure = .tectonicIsMissing }
        if !isAlone, live == nil { return result.failure = .noTeXLive }
        guard FileManager.default.isExecutableFile(atPath: trial.sandbox) else { return result.failure = .noSandbox }
        if !isAlone, let live {
            let needed = [result.engine.rawValue] + (result.engine == .xelatex ? ["xdvipdfmx"] : [])
            for program in needed where !live.has(program) { return result.failure = .missingProgram(program) }
        }

        let mainName = work.mainName
        if mainName.hasPrefix(".") || mainName.contains("\"") || mainName.unicodeScalars.contains(where: { $0.value < 32 }) {
            return result.problems.append(Self.problem(
                "TeX can't open a file with this name. Take the quotation mark, line break or leading dot out of it."))
        }

        let synced: TeXWorkFolder.Synced
        do {
            // What is typed into a hidden file does not go where the document could read it.
            let texts = texts.filter { !isHidden($0.key.path) || $0.key == project.main }
            synced = try work.sync(texts: texts, allowsMany: settings.allowsManyFiles, isStopped: { stop.isStopped })
        } catch let error as TeXWorkFolder.Failure {
            return result.failure = .files(error)
        } catch is CancellationError {
            return result.failure = .stopped
        } catch {
            return result.failure = .files(.notOurs)
        }
        if isAlone {
            await makeWithTectonic(&result, synced: synced, texts: texts, stop: stop, mayDownload: mayDownload)
            if asked(texts) == .lualatex {
                result.problems.append(TeXProblem(
                    kind: .warning, message: "This document asks for LuaLaTeX. Tectonic is XeTeX."))
            }
            return
        }
        guard let live else { return }
        var job: Job
        switch prepare(live, result.engine, synced, stop) {
        case .success(let prepared): job = prepared
        case .failure(let failure): return result.failure = failure.failure
        }
        // A finished file of a tool was removed or replaced: what the tool last read says nothing about it.
        if synced.changed.contains(where: { ["bbl", "bcf", "blg", "idx", "ind", "gls", "acr", "nls"].contains(($0 as NSString).pathExtension.lowercased()) }) {
            seen = [:]
        }
        if work.isUnfinished {
            work.clearMade()
            // What the tools made is gone with it, so they run again.
            seen = [:]
        }
        work.isUnfinished = true
        job.baseline = TeXProcess.size(of: [work.files, job.fonts])
        let compileStart = Date()
        var isWhole = false

        var passes = TeXPasses(engine: job.engine, seen: seen)
        defer { seen = passes.seen }
        var read: Set<String> = [], bibliographies: Set<String> = []
        var failed: [TeXStep] = []
        var ending = TeXProcess.Ending.exited(0)
        var steps = [TeXStep.tex(job.engine)]
        var log = Data()
        var copies = 0, isXindy = false
        while !steps.isEmpty {
            // The tools, then TeX.
            for (index, step) in steps.dropLast().enumerated() {
                ending = await run(step, job, &result)
                if case .exited(let status) = ending {
                    if case .bibtex(let name) = step { bibliographies.insert(name) }
                    // BibTeX's 1 is for warnings.
                    if case .bibtex = step { if status >= 2 { failed.append(step) } }
                    else if status != 0 { failed.append(step) }
                    continue
                }
                for skipped in steps[index...] { passes.forget(skipped) }
                break
            }
            guard case .exited = ending else { break }

            let before = helpers()
            var isAgain = false
            repeat {
                // So that what an earlier pass or compile made is never taken for this one's.
                remove([job.name + ".pdf", job.name + ".xdv", job.name + ".synctex", job.name + ".log", "missfont.log"],
                       in: job.start)
                ending = await run(.tex(job.engine), job, &result)
                log = Self.data(at: job.file("log")) ?? Data()
                guard case .exited = ending else { break }
                // Once more with a copy where a link stopped TeX from writing, or with the fonts it lacked.
                isAgain = false
                if copies < 5, let name = Self.unwritable(in: log), work.takeCopy(of: name) {
                    copies += 1
                    isAgain = true
                }
                let made = await makeFonts(&job, &result)
                ending = made.ending
                guard case .exited = ending else { break }
                isAgain = isAgain || made.isNew
            } while isAgain
            result.passes += 1
            let files = TeXLog.files(in: Self.data(at: job.file("fls")) ?? Data())
            read.formUnion(files.read)
            guard case .exited(let status) = ending else { break }

            result.problems = TeXLog.problems(in: log)
            if status != 0, !result.problems.contains(where: { $0.kind == .error }) {
                result.problems.append(Self.problem("TeX stopped without saying why (\(status))."))
            }
            let output = job.file(job.engine == .xelatex ? "xdv" : "pdf")
            // A run that TeX gave up on, or that a signal ended, may have left a file half written.
            isWhole = status < 128 && Self.isFile(output) && log.range(of: Data("Fatal error occurred".utf8)) == nil
            guard Self.isFile(output) else { break }

            isXindy = Self.isXindy(files.written)
            let left = leftBehind(files.written, job, &read, &bibliographies)
            steps = passes.next(before: before, after: left) ?? []
            if result.passes == 1, !steps.isEmpty, !result.hasErrors {
                var early = result
                ending = await publish(&early, &job)
                guard case .exited = ending else { break }
                if early.pdf != nil, !early.hasErrors {
                    early.read = originals(read)
                    first(early)
                }
            }
        }

        // Only now, or they would run in every pass: the next compile tries them again.
        for step in failed { passes.forget(step) }
        if case .exited = ending, result.passes > 0 { ending = await publish(&result, &job) }
        switch ending {
        case .exited: break
        case .timeout: result.failure = .timeout
        case .tooLarge:
            result.failure = .tooLarge
            empty(writtenSince: compileStart)
        case .tooMuchMemory: result.failure = .tooMuchMemory
        case .stopped: result.failure = result.failure ?? .stopped
        case .notStarted(let code):
            result.problems.append(Self.problem("TeX couldn't be started: \(String(cString: strerror(code)))."))
        }
        // A tool that is missing leaves a PDF without its part; one that was ended leaves none.
        if case .exited = ending {} else { (result.pdf, result.synctex) = (nil, nil) }
        if case .exited = ending, isWhole { work.isUnfinished = false }
        // XeTeX also lists a font that a document only asks about, and that is no fault.
        let isBroken = result.problems.contains { $0.kind == .error }
        result.problems += result.tools
        result.bibliography += result.tools
        for name in bibliographies.sorted() {
            let found = TeXLog.bibliography(in: Self.data(at: job.start.path + "/" + name + ".blg") ?? Data())
            result.bibliography += found
            result.problems += found
        }
        if isBroken { result.problems += job.unmade.sorted().map(TeXFonts.problem(unmade:)) }
        result.problems += notMade(job.file, isTectonic: false, isXindy: isXindy)
        if result.pdf == nil, result.failure == nil, !result.problems.contains(where: { $0.kind == .error }) {
            result.problems.append(Self.problem("TeX made no pages."))
        }
        result.read = originals(read)
        result.skipped = TeXLog.skipped(in: log)
        result.log = keep(job.file("log"), as: UUID().uuidString, "log")
    }

    /// What this app does not make yet, said once when a document asks for it.
    func notMade(_ file: (String) -> String, isTectonic: Bool, isXindy: Bool = false) -> [TeXProblem] {
        var found: [TeXProblem] = []
        func warn(_ extensions: [String], _ words: String) {
            guard extensions.contains(where: { Self.isFile(file($0)) }) else { return }
            found.append(TeXProblem(kind: .warning, message: words))
        }
        // MakeIndex needs the style the document wrote; without one it was made for `xindy`.
        // A style that an earlier compile left says nothing once the document writes one for `xindy`.
        if isTectonic || isXindy || !Self.isFile(file("ist")) {
            warn(["glo", "acn"], "Glossaries are not made yet, so the PDF is without them.")
        }
        if isTectonic { warn(["idx"], "Tectonic can’t make the index, so the PDF is without it.") }
        if isTectonic { warn(["nlo"], "The nomenclature is not made yet, so the PDF is without it.") }
        return found
    }

    private static func unwritable(in log: Data) -> String? {
        let text = String(decoding: log.suffix(4_000), as: UTF8.self)
        return text.firstMatch(of: #/can't write on file [`']([^'\n]+)'/#).map { String($0.1) }
    }

    /// Makes the fonts that the run before listed as missing, each once and fifty in one compile.
    private func makeFonts(_ job: inout Job, _ result: inout TeXResult) async
        -> (isNew: Bool, ending: TeXProcess.Ending) {
        var isNew = false
        for font in TeXFonts.missing(in: Self.data(at: job.start.path + "/missfont.log") ?? Data()) {
            guard !job.tried.contains(font.name) else { continue }
            guard job.tried.count < 50, job.live.has("mf-nowin"), job.live.has("gftopk"),
                  Self.makeFolder(job.fontFolder) else {
                job.unmade.insert(font.name)
                continue
            }
            job.tried.insert(font.name)
            var ending = await run(.metafont(font.name, dpi: font.dpi), job, &result)
            guard case .exited = ending else { return (isNew, ending) }
            let pixels = "\(font.name).\(font.dpi)"
            if Self.isFile(job.fontFolder.path + "/" + pixels + "gf") {
                ending = await run(.pixels(font.name, dpi: font.dpi), job, &result)
                if case .exited(0) = ending {
                    isNew = true
                    continue
                }
                // Half a font would be taken for a whole one from then on.
                remove([pixels + "pk"], in: job.fontFolder)
                guard case .exited = ending else { return (isNew, ending) }
            }
            job.unmade.insert(font.name)
        }
        return (isNew, .exited(0))
    }

    private struct Unready: Error { let failure: TeXFailure }

    /// The folders, the names and the rules, once the mirror is up to date.
    private func prepare(_ live: TeXLive, _ engine: TeXEngine, _ synced: TeXWorkFolder.Synced,
                         _ stop: TeXProcess.Stop) -> Result<Job, Unready> {
        let notOurs = Result<Job, Unready>.failure(Unready(failure: .files(.notOurs)))
        let temporary = work.files.appending(path: ".tmp", directoryHint: .isDirectory)
        // TeX can write neither of these folders' parent, so this path stays as it is. The folders themselves it
        // can: a link left in the place of one would be granted what it leads to.
        let own = FileID(support).url.appending(path: "TeX", directoryHint: .isDirectory)
        let fonts = work.fonts
        let biber = own.appending(path: "Biber", directoryHint: .isDirectory)
        guard Self.isFolder(work.files.path), Self.makeFolder(temporary), Self.makeFolder(fonts),
              Self.makeFolder(biber), Self.isFolder(work.start.path) else { return notOurs }

        let (stem, input) = mainNames()
        let origin = (project.main.path as NSString).deletingLastPathComponent
        guard var sandbox = projectSandbox(tex: FileID(live.root).path,
                                           texLocal: FileID(live.root.deletingLastPathComponent().appending(path: "texmf-local")).path,
                                           synced: synced) else {
            return .failure(Unready(failure: .crowdedFolder))
        }
        if let userTree {
            sandbox.userTree = FileID(userTree).path
            sandbox.userFonts = FileID(userTree.deletingLastPathComponent().appending(path: "Fonts")).path
        }

        guard Self.makeFolder(TeXFonts.folder(in: work.files.path)),
              TeXFonts.writeMap(live: live, in: TeXFonts.folder(in: work.files.path)) else { return notOurs }
        // After TeX's own folder, so that a project's files still come first.
        let fontPath = ".:" + TeXFonts.folder(in: work.files.path).path + ":"

        var environment = [
            "PATH": live.programs.path, "HOME": temporary.path, "TMPDIR": temporary.path,
            "TEXMFHOME": sandbox.userTree ?? temporary.path, "TEXMFVAR": fonts.path, "TEXMFCONFIG": temporary.path,
            "openin_any": "r", "openout_any": "r", "LC_ALL": "en_US.UTF-8",
            "PKFONTS": fontPath, "TFMFONTS": fontPath, "TEXFONTMAPS": fontPath,
        ]
        // With HOME in `.tmp`, LuaLaTeX would look for the owner's fonts there.
        if let fonts = sandbox.userFonts { environment["OSFONTDIR"] = fonts }
        return .success(Job(live: live, engine: engine, stop: stop, sandbox: sandbox, environment: environment,
                            start: work.start, origin: origin, name: stem, input: input, fonts: fonts,
                            deadline: .now + .seconds(trial.seconds)))
    }

    /// The name TeX gives what it makes, and what it is told to compile.
    func mainNames() -> (stem: String, input: [String]) {
        let mainName = work.mainName
        var stem = (mainName as NSString).deletingPathExtension
        var input = ["-&\\~".contains(mainName.prefix(1)) ? "./" + mainName : mainName]
        if let alias = work.mainAlias {
            // A leading `~` would be taken for a home folder.
            if stem.hasPrefix("~") { stem = "_" + stem.dropFirst() }
            input = ["-jobname=" + stem, alias]
        }
        return (stem, input)
    }

    /// The rules for what of the project may be read. Nil for a folder with more files than they can name.
    func projectSandbox(tex: String, texLocal: String, synced: TeXWorkFolder.Synced) -> TeXSandbox? {
        let origin = (project.main.path as NSString).deletingLastPathComponent
        var sandbox = TeXSandbox(tex: tex, texLocal: texLocal, work: work.files.path, project: FileID(project.root).path)
        if project.isFlat {
            let files = synced.flatFiles.filter { !isHidden($0) || $0 == project.main.path }
            guard files.count <= TeXSandbox.flatLimit else { return nil }
            sandbox.flatFiles = files
        } else if isHidden(origin + "/x") {
            sandbox.mainFolder = origin
        }
        return sandbox
    }

    /// Runs one program in the sandbox, and says what went wrong with a tool.
    private func run(_ step: TeXStep, _ job: Job, _ result: inout TeXResult) async -> TeXProcess.Ending {
        var sandbox = job.sandbox, environment = job.environment, folder = job.start
        // A name that starts with "-" would be taken for an option.
        func plain(_ name: String) -> String { name.hasPrefix("-") ? "./" + name : name }
        let program: String, arguments: [String]
        switch step {
        case .tex(let engine):
            program = engine.rawValue
            arguments = ["-interaction=nonstopmode", "-file-line-error"] + trial.options
                + ["-synctex=-1", "-recorder"] + (engine == .xelatex ? ["-no-pdf"] : []) + job.input
            if engine == .lualatex { sandbox.fonts = job.fonts.path }
            // Only the engines know these; BibTeX stops when given them.
            environment.merge(["max_print_line": "100000", "error_line": "254", "half_error_line": "238"]) { $1 }
        case .pdf:
            program = "xdvipdfmx"
            arguments = ["-o", plain(job.name + ".pdf"), plain(job.name + ".xdv")]
        case .bibtex(let name):
            program = "bibtex"
            arguments = [plain(name)]
        case .biber:
            program = "biber"
            arguments = [plain(job.name)]
            let unpacked = FileID(support).path + "/TeX/Biber"
            sandbox.biber = unpacked
            environment["PAR_GLOBAL_TMPDIR"] = unpacked
        case .makeindex(let name):
            program = "makeindex"
            arguments = ["-q", "-o", plain(name + ".ind"), plain(name + ".idx")]
        case .glossary(let name, let list):
            program = "makeindex"
            arguments = ["-q", "-s", plain(list.style(of: name)), "-t", plain(name + "." + list.made.log),
                         "-o", plain(name + "." + list.made.list), plain(name + "." + list.rawValue)]
        case .metafont(let name, let dpi):
            program = "mf-nowin"
            arguments = ["-base=mf", "\\mode:=ljfour; mag:=\(dpi)/600; nonstopmode; input \(name)"]
            folder = job.fontFolder
            // A project's own Metafont sources, too.
            environment["MFINPUTS"] = ".:" + job.start.path + ":"
        case .pixels(let name, let dpi):
            program = "gftopk"
            arguments = ["\(name).\(dpi)gf", "\(name).\(dpi)pk"]
            folder = job.fontFolder
        }
        guard job.live.has(program) else {
            result.failure = .missingProgram(program)
            // The document is compiled without it.
            return .exited(127)
        }
        let path = job.live.programs.appending(path: program)
        guard let all = sandbox.arguments(for: [path.path] + arguments) else {
            result.failure = .crowdedFolder
            return .stopped
        }
        let left = (job.deadline - .now) / .seconds(1)
        guard left > 0 else { return .timeout }
        let ending = await TeXProcess.run(
            URL(filePath: trial.sandbox), all, in: folder, environment: environment,
            // A folder that can't be looked into counts as `Int.max`, which is then too much.
            limits: .init(seconds: left, bytes: min(job.baseline, .max / 2) + trial.bytes, memory: trial.memory),
            grows: [work.files, job.fonts],
            stop: job.stop, started: trial.started)
        if case .exited(let status) = ending, status != 0 {
            switch step {
            case .tex, .bibtex: break   // their logs say it
            case .metafont, .pixels: break   // the font is named instead
            default:
                let said = Self.problem("\(program) couldn't do its part (\(status)).")
                if case .pdf = step { result.problems.append(said) } else { result.tools.append(said) }
            }
        }
        return ending
    }

    /// The PDF of the last pass, with its SyncTeX, copied to where it stays.
    private func publish(_ result: inout TeXResult, _ job: inout Job) async -> TeXProcess.Ending {
        if job.engine == .xelatex {
            guard Self.isFile(job.file("xdv")) else { return .exited(0) }
            var isAgain = false
            repeat {
                remove([job.name + ".pdf", "missfont.log"], in: job.start)
                let ending = await run(.pdf, job, &result)
                guard case .exited = ending else { return ending }
                let made = await makeFonts(&job, &result)
                guard case .exited = made.ending else { return made.ending }
                isAgain = made.isNew
            } while isAgain
        }
        let id = UUID().uuidString
        result.pdf = keep(job.file("pdf"), as: id, "pdf")
        result.synctex = result.pdf == nil ? nil : keep(job.file("synctex"), as: id, "synctex")
        return .exited(0)
    }

    // MARK: - What a pass left

    private static let helperExtensions: Set = ["aux", "toc", "lof", "lot", "out", "nav", "bbl", "ind", "gls", "acr", "nls"]

    /// The files TeX reads back, by path below the work folder, with a hash of each.
    private func helpers() -> [String: String] {
        var found: [String: String] = [:]
        let files = FileManager.default.enumerator(atPath: work.files.path)
        while let path = files?.nextObject() as? String {
            let ending = (path as NSString).pathExtension.lowercased()
            // Sources too, for those a document writes for its next run. A link to the project's is not followed.
            guard Self.helperExtensions.contains(ending) || TeXWorkFolder.sources.contains(ending),
                  let data = Self.data(at: work.files.path + "/" + path) else { continue }
            found[path] = Self.hash([data])
        }
        return found
    }

    /// A run that writes a style for `xindy` wrote its glossaries for it.
    private static func isXindy(_ written: Set<String>) -> Bool {
        written.contains { $0.lowercased().hasSuffix(".xdy") }
    }

    private func leftBehind(_ written: Set<String>, _ job: Job, _ read: inout Set<String>,
                            _ bibliographies: inout Set<String>) -> TeXPasses.Left {
        var left = TeXPasses.Left(helpers: helpers())
        for path in written where path.lowercased().hasSuffix(".aux") {
            guard let name = Self.name(of: path, in: job) else { continue }
            let lines = auxLines(name + ".aux", job)
            let databases = lines.flatMap { Self.arguments(of: "\\bibdata{", in: $0) }
                .flatMap { $0.split(separator: ",").map { String($0) } }
            guard !databases.isEmpty else { continue }
            let (input, found) = bibliography(name, databases, lines.map { Data($0.utf8) }, job)
            left.bibtex[name] = input
            read.formUnion(found)
            // One that has run before still has something to say.
            if seen["bibtex:" + name] != nil { bibliographies.insert(name) }
        }
        if let control = Self.data(at: job.file("bcf")), written.contains(where: { $0.hasSuffix(job.name + ".bcf") }) {
            let text = String(decoding: control, as: UTF8.self)
            let databases = text.matches(of: #/<bcf:datasource[^>]*>([^<]+)</bcf:datasource>/#).map { String($0.1) }
            let (input, found) = bibliography(job.name, databases, [control], job)
            left.biber = input
            read.formUnion(found)
        }
        // Every index, as `imakeidx` writes more than one.
        for path in written where path.lowercased().hasSuffix(".idx") {
            guard let name = Self.name(of: path, in: job),
                  let data = Self.data(at: job.start.path + "/" + name + ".idx") else { continue }
            left.index[name] = Self.hash([data])
        }
        for path in written {
            guard let list = TeXList(rawValue: (path as NSString).pathExtension), let name = Self.name(of: path, in: job),
                  let data = Self.data(at: job.start.path + "/" + name + "." + list.rawValue) else { continue }
            let style = Self.data(at: job.start.path + "/" + list.style(of: name))
            // A glossary without a style of its own is one for `xindy`, which is not run.
            if list != .nlo, style == nil || Self.isXindy(written) { continue }
            left.lists[name + "." + list.rawValue] = Self.hash([data, style ?? Data()])
        }
        return left
    }

    /// A file TeX wrote, as a tool is given it: below TeX's folder and without its extension.
    private static func name(of path: String, in job: Job) -> String? {
        let name = path.hasPrefix(job.start.path + "/") ? String(path.dropFirst(job.start.path.count + 1)) : path
        guard !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { return nil }
        return (name as NSString).deletingPathExtension
    }

    /// What BibTeX reads of an `.aux` and those it includes.
    private func auxLines(_ first: String, _ job: Job) -> [String] {
        var lines: [String] = [], seen: Set<String> = [], waiting = [first]
        while let name = waiting.popLast(), seen.count < 1_000 {
            guard seen.insert(name).inserted, let data = Self.data(at: job.start.path + "/" + name) else { continue }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                if line.hasPrefix("\\@input{") {
                    waiting += Self.arguments(of: "\\@input{", in: String(line))
                } else if ["\\citation{", "\\bibdata{", "\\bibstyle{"].contains(where: line.hasPrefix) {
                    lines.append(String(line))
                }
            }
        }
        return lines
    }

    /// With the databases' contents, so that a change to one runs the tool again.
    private func bibliography(_ name: String, _ databases: [String], _ other: [Data],
                              _ job: Job) -> (TeXPasses.Input, [String]) {
        var parts = other, found: [String] = [], isMissing = false, isOwners = false
        // A link into the project or a file in the mirror, and nothing else.
        func take(_ name: String) -> Bool {
            // A database is a link into the project, so links are followed here, and where they lead is asked.
            let real = FileID(URL(filePath: name.hasPrefix("/") ? name : job.start.path + "/" + name))
            guard real.isBelow(FileID(work.files)) || (project.contains(real) && !isHidden(real.path)),
                  let data = Self.data(at: real.path) else { return false }
            found.append(name)
            parts.append(data)
            return true
        }
        for database in databases {
            let names = database.lowercased().hasSuffix(".bib") ? [database] : [database + ".bib", database]
            if names.contains(where: take) { continue }
            isMissing = true
            // A library in the owner's own TeX folder, which BibTeX finds too.
            if let tree = job.sandbox.userTree, let data = Self.find(names, below: tree + "/bibtex/bib") {
                isOwners = true
                parts.append(data)
            }
        }
        // The style, so that an edit to one of the project's runs BibTeX again.
        for line in other {
            for style in Self.arguments(of: "\\bibstyle{", in: String(decoding: line, as: UTF8.self)) {
                _ = take(style + ".bst")
            }
        }
        // `found` may hold the style, which alone makes no bibliography.
        let hasDatabase = found.contains { !$0.hasSuffix(".bst") }
        var info = stat()
        let isSupplied = isMissing && !hasDatabase && !isOwners && lstat(job.origin + "/" + name + ".bbl", &info) == 0
        return (.init(hash: Self.hash(parts), isSupplied: isSupplied), found)
    }

    private static func find(_ names: [String], below folder: String) -> Data? {
        let files = FileManager.default.enumerator(atPath: folder)
        while let path = files?.nextObject() as? String {
            if names.contains((path as NSString).lastPathComponent) { return data(at: folder + "/" + path) }
        }
        return nil
    }

    func originals(_ paths: Set<String>) -> Set<FileID> {
        Set(paths.compactMap { work.original(of: $0) })
    }

    // MARK: - Files

    /// Whether a path in the project has a name starting with a dot below the root.
    nonisolated func isHidden(_ path: String) -> Bool {
        let root = FileID(project.root).path
        guard path.hasPrefix(root + "/") else { return false }
        return path.dropFirst(root.count + 1).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    static func problem(_ message: String) -> TeXProblem {
        TeXProblem(kind: .error, path: nil, line: nil, message: message, advice: nil, missing: nil)
    }

    static func hash(_ parts: [Data]) -> String {
        var hash = SHA256()
        for part in parts {
            withUnsafeBytes(of: part.count) { hash.update(bufferPointer: $0) }
            hash.update(data: part)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func arguments(of command: String, in line: String) -> [String] {
        guard line.hasPrefix(command), let end = line.lastIndex(of: "}") else { return [] }
        let start = line.index(line.startIndex, offsetBy: command.count)
        return start <= end ? [String(line[start..<end])] : []
    }

    /// Opens a regular file by a path with no link in it, and no other.
    private static func descriptor(at path: String, _ flags: Int32 = O_RDONLY) -> Int32? {
        let descriptor = open(path, flags | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    /// Nil for a link, a folder or a pipe, so that nothing a document planted leads the app elsewhere.
    static func data(at path: String, limit: Int = 64 << 20) -> Data? {
        guard let descriptor = descriptor(at: path) else { return nil }
        return try? FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).read(upToCount: limit) ?? Data()
    }

    static func isFile(_ path: String) -> Bool {
        guard let descriptor = descriptor(at: path) else { return false }
        close(descriptor)
        return true
    }

    static func isFolder(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    /// A folder of the app's own. A link or file found in its place is removed, never followed.
    static func makeFolder(_ folder: URL) -> Bool {
        var info = stat()
        if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR { unlink(folder.path) }
        mkdir(folder.path, 0o700)
        return isFolder(folder.path)
    }

    /// Removes files by name from a folder reached without following any link.
    func remove(_ names: [String], in folder: URL) {
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return }
        defer { close(parent) }
        for name in names where !name.contains("/") { unlinkat(parent, name, 0) }
    }

    /// Copies a file TeX made into `shown`, which TeX can't write. Only the newest few stay.
    func keep(_ path: String, as name: String, _ extension: String) -> URL? {
        guard Self.isFolder(work.shown.path), let source = Self.descriptor(at: path) else { return nil }
        defer { close(source) }
        let copy = work.shown.appending(path: "tex-\(name).\(`extension`)", directoryHint: .notDirectory)
        let target = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard target >= 0 else { return nil }
        defer { close(target) }
        guard fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else { return nil }
        // The app's own files, in its own folder: older ones of the same kind.
        var older: [(String, Int, Int)] = []
        for file in (try? FileManager.default.contentsOfDirectory(atPath: work.shown.path)) ?? []
        where file.hasPrefix("tex-") && file.hasSuffix("." + `extension`) {
            var info = stat()
            if lstat(work.shown.path + "/" + file, &info) == 0 {
                older.append((file, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec))
            }
        }
        // When the caller says what it keeps, the rest goes before the next compile instead.
        if keeping == nil {
            remove(older.sorted { ($0.1, $0.2) > ($1.1, $1.2) }.dropFirst(3).map(\.0), in: work.shown)
        }
        return copy
    }

    /// Removes the finished files that `kept` does not name, from a folder reached without following any link. Only
    /// names that `keep` gives are touched.
    static func letGo(in folder: URL, allBut kept: Set<URL>) {
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return }
        defer { close(parent) }
        let names = Set(kept.map(\.lastPathComponent))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("tex-") && !names.contains(name) {
            unlinkat(parent, name, 0)
        }
    }

    /// After a document wrote without end, what it wrote gives the disk back. The files stay, empty; one with a
    /// second name somewhere is left as it is.
    func empty(writtenSince start: Date, also: [URL] = []) {
        for folder in [work.files, work.fonts] + also {
            let files = FileManager.default.enumerator(atPath: folder.path)
            while let path = files?.nextObject() as? String {
                guard let descriptor = Self.descriptor(at: folder.path + "/" + path, O_WRONLY) else { continue }
                var info = stat()
                if fstat(descriptor, &info) == 0, info.st_nlink == 1, info.st_size > 1 << 20,
                   info.st_mtimespec.tv_sec >= Int(start.timeIntervalSince1970) {
                    ftruncate(descriptor, 0)
                }
                close(descriptor)
            }
        }
    }
}
