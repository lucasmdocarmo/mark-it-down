import Foundation
import MarkITDownCore

/// The compiling of one main file, shared by all panes that show it: when, with which text, and what came of it.
@MainActor final class TeXJob {
    enum Phase: Equatable { case idle, waiting, running(since: Date) }

    /// A longer compile than this is not repeated while typing, only on save.
    private static let slow = 3.0
    private static let pause = 0.3

    /// Another one only when Include the Folder Above changes it.
    private(set) var project: TeXProject
    private(set) var phase = Phase.idle
    private(set) var last: TeXResult?                 // the newest compile, for the problems
    private(set) var shown: TeXResult?                // the PDF to show
    /// The last compile had errors or made nothing, so `shown` is an earlier one.
    private(set) var isOld = false

    private(set) var settings: TeXSettings
    /// The views that show it, which the desk keeps.
    var users: Set<ObjectIdentifier> = []

    private weak var desk: TeXDesk?
    private let main: FileID
    private var compiler: (any TeXCompiling)?
    private var isRunning = false, isEnded = false
    /// What the compile that runs was told about downloading.
    private var isDownloading = false
    /// Tectonic's starting files as they come in, while a compile waits for them.
    private(set) var download: (done: Int, total: Int)?
    private var mostDownloaded = 0
    var mayDownload: Bool? { desk?.mayDownload() }
    /// The ticket of the compile whose first PDF may still come.
    private var current: Int?
    /// The pause after the last key or save, and whether a save or the disk asked for it.
    private var delay: Task<Void, Never>?
    private var delayIsAsked = false
    /// One more after this one: asked for, or only typed.
    private var isAsked = false, isTyped = false
    /// Edited since the newest compile took its text.
    private(set) var isStale = false
    /// What was shown when the compile that runs began.
    private var before: TeXResult?
    /// `before`, if it may take a PDF's place again: one without errors of TeX's, and of a whole compile.
    private var good: TeXResult? { before.flatMap { $0.isUnfinished || $0.isFirstPass ? nil : $0 } }
    private var lastSeconds = 0.0
    /// What the last compile read, and what its state on the disk was; the missing files it would have read, too.
    private var reads: Set<FileID> = []
    private var watched: [FileID: Stamp] = [:]
    /// Edited while compiling, before it was known to be read; and saved while compiling.
    private var typed: Set<FileID> = [], written: Set<FileID> = []

    private var isSlow: Bool { lastSeconds > Self.slow }
    /// The text is ahead of the PDF, and typing alone won't bring it up to date.
    var isBehind: Bool { isStale && (settings.trigger != .automatic || isSlow) }

    /// What a job leaves behind for the next one of the same main file: the PDF and what is known of it.
    struct Kept {
        fileprivate let shown, last: TeXResult?
        fileprivate let isOld: Bool
        fileprivate var isStale: Bool
        fileprivate let seconds: Double
        fileprivate let reads: Set<FileID>
        fileprivate let watched: [FileID: Stamp]
        fileprivate let main: FileID

        /// Typed while no job was there to hear it.
        mutating func edited(_ file: FileID) {
            if file == main || reads.contains(file) { isStale = true }
        }
    }

    /// Nil where there is no PDF to keep.
    var kept: Kept? {
        guard shown != nil else { return nil }
        // A first pass whose compile is given up here gives way to the good one it replaced.
        let back = shown?.isFirstPass == true ? good : nil
        return Kept(shown: back ?? shown, last: last, isOld: isOld || back != nil, isStale: isStale || isRunning,
                    seconds: lastSeconds,
                    reads: reads, watched: watched, main: main)
    }

    /// Before its first compile.
    func restore(_ kept: Kept) {
        (shown, last, isOld, isStale) = (kept.shown, kept.last, kept.isOld, kept.isStale)
        (lastSeconds, reads, watched) = (kept.seconds, kept.reads, kept.watched)
        // For the jumps, also where nothing is compiled again yet.
        compiler = try? desk?.compiler(for: project)
    }

    /// For a TeX Live that wasn't there when the compiler was made.
    func forgetCompiler() { compiler = nil }

    func lookForTeXLive() { desk?.lookForTeXLive() }

    init(main: FileID, desk: TeXDesk) {
        self.main = main
        self.desk = desk
        settings = desk.settings(main)
        project = TeXProject(main: main, settings: settings, home: desk.home)
    }

    /// ⌘B.
    func compile() {
        guard !isEnded else { return }
        cancelDelay()
        if isRunning { isAsked = true } else { desk?.start(self) }
    }

    func stop() {
        cancelDelay()
        (isAsked, isTyped) = (false, false)
        desk?.drop(self)
        compiler?.stop()
        guard !isRunning, phase != .idle else { return }
        phase = .idle
        tell()
    }

    /// The last view is gone: nothing more is said, and what still comes is dropped.
    func end() {
        isEnded = true
        stop()
    }

    // MARK: - Names

    func texPath(of file: FileID) async -> String? { await compiler?.texPath(of: file) }
    func original(of path: String) async -> FileID? { await compiler?.original(of: path) }

    // MARK: - What happens to files

    func edited(_ file: FileID) {
        if file == main || reads.contains(file) {
            let wasBehind = isBehind
            isStale = true
            if settings.trigger == .automatic, !isSlow { schedule(asked: false) }
            if isBehind != wasBehind { tell() }
        } else if isRunning {
            typed.insert(file)
        }
    }

    func saved(_ file: FileID) {
        if isRunning { written.insert(file) }
        // A new one may be one that was missing.
        guard file == main || reads.contains(file) else { return look() }
        // Ours, and so no change to find on the disk later.
        watched[file] = Stamp(file)
        // One that runs may turn out slow, and then nothing else would ask for this text.
        if isStale, settings.trigger == .onSave || settings.trigger == .automatic && (isSlow || isRunning) {
            schedule(asked: true)
        }
    }

    /// Compiles if another program changed a file that was read, or made one that was missing.
    func look() {
        let files = Array(watched.keys)
        guard !files.isEmpty else { return }
        Task {
            guard let found = try? await offMain({ Stamp.all(files) }), !isEnded else { return }
            let isChanged = found.contains { watched[$0.key] != nil && watched[$0.key] != $0.value }
            guard isChanged else { return }
            watched.merge(found) { $1 }
            isStale = true
            if settings.trigger != .byHand { schedule(asked: true) }
            tell()
        }
    }

    func takeSettings() {
        guard let desk else { return }
        let old = settings, new = desk.settings(main)
        guard new != old else { return }
        settings = new
        if new.levelsAbove != old.levelsAbove {
            compiler?.stop()
            compiler = nil
            project = TeXProject(main: main, settings: new, home: desk.home)
        }
        if new.engine != old.engine || new.levelsAbove != old.levelsAbove
            || new.allowsManyFiles != old.allowsManyFiles {
            compile()
        } else if new.trigger == .automatic, isStale {
            schedule(asked: false)
        }
        if new.trigger != old.trigger { tell() }
    }

    /// The owner allowed Tectonic's downloads, or took that back, which also ends one that runs.
    func consentChanged() {
        let now = mayDownload == true
        if isRunning, now != isDownloading {
            if !now { compiler?.stop() }
            compile()
        } else if now, last?.failure == .needsConsent {
            compile()
        } else {
            tell()
        }
    }

    func fetched(_ done: Int, of total: Int) {
        // They may be told out of order.
        guard isRunning, !isEnded, done >= mostDownloaded else { return }
        mostDownloaded = done
        download = done < total ? (done, total) : nil
        tell()
    }

    // MARK: - One compile

    private func schedule(asked: Bool) {
        delay?.cancel()
        delayIsAsked = delayIsAsked || asked
        if !isRunning, phase == .idle {
            phase = .waiting
            tell()
        }
        delay = Task { [weak self] in
            do { try await self?.desk?.clock.sleep(Self.pause) } catch { return }
            guard !Task.isCancelled else { return }
            self?.delayIsOver()
        }
    }

    private func delayIsOver() {
        let asked = delayIsAsked
        cancelDelay()
        if isRunning {
            if asked { isAsked = true } else { isTyped = true }
        } else if asked || !isSlow {
            desk?.start(self)
        } else if desk?.isWaiting(self) != true {
            phase = .idle
            tell()
        }
    }

    private func cancelDelay() {
        delay?.cancel()
        delay = nil
        delayIsAsked = false
    }

    /// The desk's: it has to wait for another project's compile.
    func queued() {
        guard phase != .waiting else { return }
        phase = .waiting
        tell()
    }

    /// False when there is nothing to run.
    func begin() -> Bool {
        guard let desk, !isEnded else { return false }
        cancelDelay()
        (isStale, isAsked, isTyped) = (false, false, false)
        (typed, written) = ([], [])
        let compiler: any TeXCompiling
        do {
            compiler = try self.compiler ?? desk.compiler(for: project)
        } catch {
            let failure = error as? TeXWorkFolder.Failure ?? .notOurs
            last = TeXResult(engine: settings.engine ?? .pdflatex, failure: .files(failure))
            isOld = shown != nil
            phase = .idle
            tell()
            return false
        }
        self.compiler = compiler
        before = shown
        let ticket = compiler.ticket(), settings = settings, project = project, main = main
        let keeping = Set([shown?.pdf, shown?.synctex, last?.pdf, last?.synctex, last?.log].compactMap { $0 })
        isRunning = true
        isDownloading = desk.mayDownload() == true
        (download, mostDownloaded) = (nil, 0)
        let mayDownload = isDownloading
        current = ticket.number
        phase = .running(since: desk.clock.now())
        let documents = desk.documents
        Task {
            let texts = await documents.unsavedTexts(below: project.root)
            let began = Date()
            let result = await compiler.compile(
                texts: texts, settings: settings, ticket: ticket, keeping: keeping,
                mayDownload: mayDownload, first: { early in Task { @MainActor in self.show(early, of: ticket) } })
            current = nil
            let isWhole = result.failure != .stopped && !result.hasErrors
            let read = isWhole ? result.read : reads.union(result.read)
            let files = Array(read.union([main]).union(Self.missing(result, project)))
            let found = (try? await offMain { Stamp.all(files) }) ?? [:]
            finish(result, read: read, found: found, began: began)
        }
        tell()
        return true
    }

    private func show(_ early: TeXResult, of ticket: TeXCompiler.Ticket) {
        guard !isEnded, current == ticket.number else { return }
        var early = early
        early.isFirstPass = true
        (shown, isOld) = (early, false)
        tell()
    }

    private func finish(_ result: TeXResult, read: Set<FileID>, found: [FileID: Stamp], began: Date) {
        isRunning = false
        download = nil
        desk?.done()
        guard !isEnded else { return }
        last = result
        reads = read
        // One that changed while TeX ran may have been read before that: it is to be found changed.
        watched = Dictionary(uniqueKeysWithValues: found.map { file, stamp in
            (file, stamp.isAfter(began) && !written.contains(file) ? Stamp.changed : stamp)
        })
        if result.failure != .stopped {
            lastSeconds = result.seconds
            if result.pdf != nil, !result.isUnfinished {
                (shown, isOld) = (result, false)
            } else if let good {
                // The good one it began with, also where a first PDF of this compile has taken its place.
                (shown, isOld) = (good, true)
            } else if result.pdf != nil {
                (shown, isOld) = (result, false)
            } else {
                isOld = shown != nil
            }
        } else if shown?.isFirstPass == true, let good {
            (shown, isOld) = (good, true)
        }
        phase = delay == nil ? .idle : .waiting
        let again = isAsked || isTyped && !isSlow
        (isAsked, isTyped) = (false, false)
        tell()
        if again {
            desk?.start(self)
        } else if !typed.isDisjoint(with: reads) {
            // Typed in a file before it was known to be read.
            isStale = true
            if settings.trigger == .automatic, !isSlow {
                schedule(asked: false)
            } else if settings.trigger != .byHand, !written.isDisjoint(with: typed.intersection(reads)) {
                schedule(asked: true)
            }
            tell()
        }
    }

    private func tell() {
        guard !isEnded else { return }
        desk?.onChange(self)
    }

    /// Where the files TeX missed would be, with the endings it may have left out.
    private static func missing(_ result: TeXResult, _ project: TeXProject) -> [FileID] {
        let names = result.skipped + result.problems.compactMap(\.missing)
        let folders = Set([project.root, project.main.url.deletingLastPathComponent()])
        return names.flatMap { name -> [FileID] in
            let endings = (name as NSString).pathExtension.isEmpty
                ? ["", ".tex", ".pdf", ".png", ".jpg", ".jpeg", ".sty", ".cls"] : [""]
            return folders.flatMap { folder in
                endings.map { FileID(folder.appending(path: name + $0)) }.filter(project.contains)
            }
        }
    }
}

/// What the disk says about a file, to tell whether it is another one now.
fileprivate struct Stamp: Equatable, Sendable {
    var size: off_t = -1, seconds = 0, nanoseconds = 0

    /// No file has this one.
    static let changed = Stamp(size: -2)

    init(size: off_t) { self.size = size }

    init(_ file: FileID) {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return }
        (size, seconds, nanoseconds) = (info.st_size, info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }

    func isAfter(_ date: Date) -> Bool { Double(seconds) + Double(nanoseconds) / 1e9 > date.timeIntervalSince1970 }

    static func all(_ files: [FileID]) -> [FileID: Stamp] {
        Dictionary(files.map { ($0, Stamp($0)) }) { first, _ in first }
    }
}
