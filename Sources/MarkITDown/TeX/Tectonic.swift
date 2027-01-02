import CryptoKit
import Darwin
import Foundation
import MarkITDownCore

/// The TeX engine that comes with the app: one program, which is XeTeX.
struct Tectonic: Sendable {
    let program: URL

    static func find(in app: URL = Bundle.main.bundleURL) -> Tectonic? {
        let program = FileID(app.appending(path: "Contents/Helpers/tectonic")).url
        return FileManager.default.isExecutableFile(atPath: program.path) ? Tectonic(program: program) : nil
    }

    /// What follows a run without network.
    enum Next: Equatable { case done, download, needsConsent }

    /// A file that the bundle holds and is not there is asked for. So is the network when the preamble is not the
    /// one of the last run with it: an optional file that isn't cached is otherwise left out without a word.
    static func next(isMissing: Bool, isChanged: Bool, mayDownload: Bool) -> Next {
        if mayDownload { return isMissing || isChanged ? .download : .done }
        return isMissing ? .needsConsent : .done
    }

    static func arguments(input: [String], dependencies: String, downloads: Bool) -> [String] {
        ["-X", "compile", "--untrusted"] + (downloads ? [] : ["--only-cached"])
            + ["--bundle", TectonicCache.bundle.absoluteString, "--synctex", "--keep-logs", "--keep-intermediates",
               "-Z", "continue-on-errors", "--makefile-rules", dependencies] + input
    }

    /// A run with network is remembered as good only when no download went wrong in it: a file that didn't come is
    /// later left out without a word. The document's own mistakes have a line, or name a file that `unfetched`, those
    /// the bundle has and that are still missing, doesn't; or the run without network, `before`, said the same.
    /// They may stand without a second run at every compile. From 128 on a signal ended it.
    static func isGood(status: Int32, problems: [TeXProblem], unfetched: Set<String>, output: Data,
                       before: (problems: [TeXProblem], output: Data)) -> Bool {
        guard status < 128 else { return false }
        let known = Set(before.problems.map(\.message))
        let isOwn = { (problem: TeXProblem) in
            problem.missing.map { !unfetched.contains($0) } ?? (problem.line != nil || known.contains(problem.message))
        }
        guard problems.allSatisfy({ $0.kind != .error || isOwn($0) }) else { return false }
        let said = String(decoding: output, as: UTF8.self)
        let refused = { (text: String) in Set(text.matches(of: #/open of input [^\n]* failed/#).map { String($0.0) }) }
        return !said.contains("failed to download")
            && refused(said).isSubset(of: refused(String(decoding: before.output, as: UTF8.self)))
    }

    /// Nil: the network is what is missing.
    static func words(for failure: TectonicCache.Failure) -> String? {
        switch failure {
        case .noNetwork: nil
        case .tooLarge: "Tectonic’s packages would take more than 1 GB."
        case .notWritable: "Tectonic’s packages couldn’t be saved. The disk may be full."
        case .badAnswer: "The server of Tectonic’s packages didn’t send them as expected. Try again later."
        case .tooSlow: "Tectonic’s starting files didn’t come within 10 minutes. The next try goes on from here."
        }
    }

    /// A `.tex` file that a `.tex` file of the project asks for is the owner's own: the bundle's file of the
    /// same name is not what was meant.
    static func isOwners(_ problem: TeXProblem, isInProject: (String) -> Bool) -> Bool {
        guard problem.missing?.hasSuffix(".tex") == true, let path = problem.path, path.hasSuffix(".tex")
        else { return false }
        return isInProject(path)
    }

    /// Moves files by name between two folders of the app's own, following no link.
    static func move(_ names: [String], from: URL, to: URL) {
        let source = open(from.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        let target = open(to.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        defer { (close(source), close(target)) }
        guard source >= 0, target >= 0 else { return }
        for name in names where !name.contains("/") { renameat(source, name, target, name) }
    }

    // MARK: - Clones

    /// A clone that holds more than `limit` is removed, to be made anew.
    static func dropClone(_ clone: URL, over limit: Int) -> Bool {
        guard TeXProcess.size(of: [clone]) > limit else { return false }
        try? FileManager.default.removeItem(at: clone)
        forget(clone)
        return true
    }

    /// Beside a clone: the preamble whose files it has. A new one starts without them.
    private static func forget(_ clone: URL) {
        unlink(clone.deletingLastPathComponent().appending(path: "preamble").path)
    }

    /// Beside a clone: says that the app made it, and when it was last compiled with. TeX can't write there.
    static let marker = "clone-of-tectonic"
    private static let magic = Data("MarkITDown Tectonic clone\n".utf8)

    /// Marks `own` as in use until the file returned is closed.
    static func use(_ own: URL) -> Int32 {
        let file = open(own.appending(path: marker).path, O_RDWR | O_CREAT | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard file >= 0 else { return file }
        flock(file, LOCK_SH)
        _ = magic.withUnsafeBytes { pwrite(file, $0.baseAddress, $0.count, 0) }
        futimes(file, nil)
        return file
    }

    /// Removes the clones of projects not compiled since `limit`, below the app's own `Work` folder: only a
    /// `cache` folder beside a marker of the app's, in a folder named as the app names a project's, reached
    /// through no link, and that no compile holds.
    static func removeOldClones(in work: URL, before limit: Date) {
        for key in (try? FileManager.default.contentsOfDirectory(atPath: work.path)) ?? []
        where key.wholeMatch(of: #/[0-9a-f]{16}/#) != nil {
            let own = work.appending(path: key + "/tectonic", directoryHint: .isDirectory)
            let file = open(own.appending(path: marker).path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { continue }
            defer { close(file) }
            var info = stat()
            var said = [UInt8](repeating: 0, count: magic.count)
            guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mtimespec.tv_sec < Int(limit.timeIntervalSince1970),
                  said.withUnsafeMutableBytes({ read(file, $0.baseAddress, $0.count) }) == magic.count,
                  Data(said) == magic, flock(file, LOCK_EX | LOCK_NB) == 0 else { continue }
            let clone = own.appending(path: "cache", directoryHint: .notDirectory)
            guard lstat(clone.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            try? FileManager.default.removeItem(at: clone)
            forget(clone)
        }
    }

    /// The file it was about to write when the sandbox refused, which is where a link of the mirror stands.
    static func unwritable(in output: String) -> String? {
        guard let refused = output.range(of: "error: Operation not permitted"),
              let named = output[..<refused.lowerBound].matches(of: #/Writing `([^`\n]+)`/#).last else { return nil }
        return String(named.1)
    }
}

extension TeXCompiler {
    private struct Run {
        var ending: TeXProcess.Ending
        var output = Data(), log = Data()
    }

    /// One compile with Tectonic, once the mirror is up to date. It does its own passes.
    func makeWithTectonic(_ result: inout TeXResult, synced: TeXWorkFolder.Synced, texts: [FileID: Data],
                          stop: TeXProcess.Stop, mayDownload: Bool) async {
        guard let tectonic, let cache else { return result.failure = .tectonicIsMissing }
        if !(await cache.isReady) {
            guard mayDownload else { return result.failure = .needsConsent }
            let download = Task { [progress] in try await cache.prepare(progress: progress) }
            if stop.then({ download.cancel() }) { download.cancel() }
            do {
                try await download.value
            } catch {
                if !stop.isStopped, let words = (error as? TectonicCache.Failure).flatMap(Tectonic.words) {
                    return result.problems.append(Self.problem(words))
                }
                return result.failure = stop.isStopped ? .stopped : .noNetwork
            }
            stop.then(nil)
        }

        // The cache and what the app keeps about it. TeX writes only the first.
        let own = work.fonts.deletingLastPathComponent().appending(path: "tectonic", directoryHint: .isDirectory)
        let clone = own.appending(path: "cache", directoryHint: .isDirectory)
        let temporary = work.files.appending(path: ".tmp", directoryHint: .isDirectory)
        guard Self.makeFolder(own) else { return result.failure = .files(.notOurs) }
        let inUse = Tectonic.use(own)
        defer { close(inUse) }
        Tectonic.removeOldClones(in: own.deletingLastPathComponent().deletingLastPathComponent(),
                                 before: Date(timeIntervalSinceNow: -30 * 86_400))
        var isDropped = Tectonic.dropClone(clone, over: trial.bytes)
        guard await cache.clone(into: clone), Self.makeFolder(temporary), Self.isFolder(work.start.path) else {
            if await cache.cannotClone {
                return result.problems.append(Self.problem(
                    "Tectonic can’t run: the app’s support folder is on a disk that can’t clone files (APFS can)."))
            }
            return result.failure = .files(.notOurs)
        }
        // Tectonic has no option for the name of what it makes.
        let (stem, input) = work.mainAlias.map { (($0 as NSString).deletingPathExtension, [$0]) } ?? mainNames()
        guard let rules = projectSandbox(tex: "", texLocal: "", synced: synced) else {
            return result.failure = .crowdedFolder
        }
        let start = work.start
        func file(_ extension: String) -> String { start.path + "/" + stem + "." + `extension` }
        let dependencies = temporary.path + "/mid-dependencies"
        let environment = [
            // A folder that nothing can be put into: Tectonic reads its configuration from the home folder.
            "HOME": "/var/empty", "TMPDIR": temporary.path, "PATH": "/nonexistent", "TECTONIC_CACHE_DIR": clone.path,
        ]
        let baseline = TeXProcess.size(of: [work.files, own])
        let compileStart = Date()
        if work.isUnfinished { work.clearMade() }
        work.isUnfinished = true

        func run(downloads: Bool) async -> Run {
            var sandbox = rules
            sandbox.alone = .init(program: tectonic.program.path, cache: clone.path, downloads: downloads)
            let arguments = Tectonic.arguments(input: input, dependencies: dependencies, downloads: downloads)
            guard let all = sandbox.arguments(for: [tectonic.program.path] + arguments) else {
                return Run(ending: .notStarted(E2BIG))
            }
            let deadline = ContinuousClock.now + .seconds(downloads ? trial.downloadSeconds : trial.seconds)
            var copies = 0
            while true {
                remove(["pdf", "synctex.gz", "log", "blg"].map { stem + "." + $0 }, in: start)
                let left = (deadline - .now) / .seconds(1)
                guard left > 0 else { return Run(ending: .timeout) }
                let parent = open(own.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                unlinkat(parent, "output.txt", 0)
                let output = openat(parent, "output.txt", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                close(parent)
                guard output >= 0 else { return Run(ending: .notStarted(errno)) }
                let ending = await TeXProcess.run(
                    URL(filePath: trial.sandbox), all, in: start, environment: environment,
                    limits: .init(seconds: left, bytes: min(baseline, .max / 2) + trial.bytes, memory: trial.memory),
                    grows: [work.files, own], stop: stop, output: output, started: trial.started)
                close(output)
                let said = Self.data(at: own.path + "/output.txt", limit: 4 << 20) ?? Data()
                if case .exited(let status) = ending, status != 0, copies < 5,
                   let name = Tectonic.unwritable(in: String(decoding: said, as: UTF8.self)), work.takeCopy(of: name) {
                    copies += 1
                    continue
                }
                return Run(ending: ending, output: said, log: Self.data(at: file("log")) ?? Data())
            }
        }

        func problems(of run: Run) -> [TeXProblem] {
            var found = TeXLog.tectonic(output: run.output, log: run.log)
            if case .exited(let status) = run.ending, status != 0, !found.contains(where: { $0.kind == .error }) {
                let said = String(decoding: run.output, as: UTF8.self).split(whereSeparator: \.isNewline)
                    .last { $0.hasPrefix("error: ") }?.dropFirst(7).prefix(300)
                found.append(Self.problem(said.map { "Tectonic couldn't finish: \($0)" }
                    ?? "Tectonic stopped without saying why (\(status))."))
            }
            return found
        }

        var last = await run(downloads: false)
        var found = problems(of: last)
        var failure: TeXFailure?
        var downloaded = false
        if case .exited = last.ending {
            var missing = false
            let asked = found.filter { !Tectonic.isOwners($0) {
                // A saved file is a link into the project, an unsaved one a file of the mirror.
                work.original(of: $0) != nil || Self.isFile(start.path + "/" + $0)
            } }
            for name in Set(asked.compactMap(\.missing)) where await cache.has(name) { missing = true }
            let preamble = preambleHash(texts)
            let saved = Self.data(at: own.path + "/preamble").map { String(decoding: $0, as: UTF8.self) }
            switch Tectonic.next(isMissing: missing, isChanged: preamble != saved, mayDownload: mayDownload) {
            case .done: break
            case .needsConsent: failure = .needsConsent
            case .download:
                // A look for the network that a stop ends too.
                let check = Task { await cache.isOnline() }
                if stop.then({ check.cancel() }) { check.cancel() }
                let isOnline = await check.value
                stop.then(nil)
                // Without the network, what the run without it made stands.
                if stop.isStopped {
                    failure = .stopped
                } else if isOnline {
                    if Tectonic.dropClone(clone, over: trial.bytes) {
                        isDropped = true
                        _ = await cache.clone(into: clone)
                    }
                    // A whole PDF of the run without network waits where TeX can't write, in case this one fails.
                    let made = ["pdf", "synctex.gz", "log", "blg"].map { stem + "." + $0 }
                    let aside = own.appending(path: "offline", directoryHint: .isDirectory)
                    let offline = (run: last, found: found)
                    var isAside = false
                    if !missing, case .exited(0) = last.ending, !found.contains(where: { $0.kind == .error }),
                       Self.isFile(file("pdf")), Self.makeFolder(aside) {
                        remove(made, in: aside)
                        Tectonic.move(made, from: start, to: aside)
                        isAside = true
                    }
                    remove(["preamble"], in: own)
                    last = await run(downloads: true)
                    found = problems(of: last)
                    downloaded = true
                    var isOver = false
                    if case .exited(let status) = last.ending {
                        isOver = Self.isFile(file("pdf"))
                        var unfetched: Set<String> = []
                        for name in Set(found.compactMap(\.missing)) where await cache.has(name) { unfetched.insert(name) }
                        if isOver || !isAside,
                           Tectonic.isGood(status: status, problems: found, unfetched: unfetched, output: last.output,
                                           before: (offline.found, offline.run.output)) {
                            try? Data(preamble.utf8).write(to: own.appending(path: "preamble"), options: .atomic)
                        }
                    }
                    if isAside, !isOver, !stop.isStopped {
                        if last.ending == .tooLarge { empty(writtenSince: compileStart, also: [clone]) }
                        await cache.repair(clone)
                        remove(made, in: start)
                        Tectonic.move(made, from: aside, to: start)
                        (last, found) = offline
                        downloaded = false
                        found.append(TeXProblem(kind: .warning, message:
                            "Tectonic couldn’t check for more packages. This PDF is from what it already has."))
                    }
                } else if missing {
                    failure = .noNetwork
                }
            }
        }

        switch last.ending {
        case .exited(let status):
            if status != 0, downloaded { await cache.repair(clone) }
        case .timeout: failure = .timeout
        case .tooLarge:
            failure = .tooLarge
            empty(writtenSince: compileStart, also: [clone])
        case .tooMuchMemory: failure = .tooMuchMemory
        case .stopped: failure = .stopped
        case .notStarted(let code):
            found.append(Self.problem("Tectonic couldn't be started: \(String(cString: strerror(code)))."))
        }
        let isOver = if case .exited = last.ending { true } else { false }
        if !isOver { await cache.repair(clone) }

        for index in found.indices where found[index].missing != nil {
            let name = found[index].missing!, isFont = found[index].message.hasPrefix("Font ")
            found[index].isTectonic = true
            guard isFont || [".sty", ".cls", ".bst"].contains(where: name.hasSuffix) else { continue }
            found[index].advice = await cache.has(name) ? "Tectonic has not downloaded it yet."
                : "It is not among Tectonic’s \(isFont ? "fonts" : "packages"). "
                    + "Put the file in the project folder, or use TeX Live."
        }
        if isDropped {
            found.append(TeXProblem(kind: .warning, message:
                "This project’s copy of Tectonic’s packages had passed 1 GB. It was removed and made anew."))
        }
        result.passes = 1
        result.failure = failure
        result.problems = found
        result.bibliography = TeXLog.bibliography(in: Self.data(at: file("blg")) ?? Data())
        result.problems += result.bibliography
        if Self.isFile(file("bcf")), !Self.isFile(file("bbl")) {
            result.problems.append(TeXProblem(
                kind: .warning, message: "Tectonic can’t run Biber, so the PDF is without the bibliography."))
        }
        result.problems += notMade(file, isTectonic: true)
        if isOver, Self.isFile(file("pdf")) {
            result.pdf = keep(file("pdf"), as: UUID().uuidString, "pdf")
            // SyncTeX comes packed, and is kept as the other engines write it.
            let plain = own.appending(path: "synctex")
            remove(["synctex"], in: own)
            if let pdf = result.pdf, let packed = Self.data(at: file("synctex.gz")),
               let text = Gzip.inflate(packed, limit: 256 << 20), (try? text.write(to: plain)) != nil {
                let id = String(pdf.deletingPathExtension().lastPathComponent.dropFirst(4))
                result.synctex = keep(plain.path, as: id, "synctex")
                remove(["synctex"], in: own)
            }
            work.isUnfinished = false
        }
        if result.pdf == nil, result.failure == nil, !result.problems.contains(where: { $0.kind == .error }) {
            result.problems.append(Self.problem("TeX made no pages."))
        }
        result.read = originals(dependenciesRead(at: dependencies))
        result.skipped = TeXLog.skipped(in: last.log)
        result.log = keep(file("log"), as: UUID().uuidString, "log")
    }

    /// The main file up to its text, and the project's own packages and classes.
    private func preambleHash(_ texts: [FileID: Data]) -> String {
        let main = String(decoding: texts[project.main] ?? Self.data(at: project.main.path) ?? Data(), as: UTF8.self)
        var parts = [Data((main.components(separatedBy: "\\begin{document}").first ?? main).utf8)]
        var packages: [String] = []
        let files = FileManager.default.enumerator(atPath: work.files.path)
        while let path = files?.nextObject() as? String {
            if ["sty", "cls"].contains((path as NSString).pathExtension.lowercased()) { packages.append(path) }
        }
        for path in packages.sorted() {
            // A link of the mirror leads into the project, or is not read.
            let real = FileID(work.files.appending(path: path))
            guard real.isBelow(FileID(work.files)) || (project.contains(real) && !isHidden(real.path)) else { continue }
            parts.append(Data(path.utf8))
            parts.append(Self.data(at: real.path) ?? Data())
        }
        return Self.hash(parts)
    }

    /// The files of the mirror that Tectonic's list of dependencies names. It escapes nothing, so each file is
    /// looked for in it rather than the list taken apart.
    private func dependenciesRead(at path: String) -> Set<String> {
        guard let data = Self.data(at: path, limit: 4 << 20) else { return [] }
        let list = " " + String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).joined(separator: " ") + " "
        var found: Set<String> = []
        let files = FileManager.default.enumerator(atPath: work.files.path)
        while let below = files?.nextObject() as? String {
            let full = work.files.path + "/" + below
            if list.contains(" " + full + " ") || list.contains(" " + below + " ") { found.insert(full) }
        }
        return found
    }
}
