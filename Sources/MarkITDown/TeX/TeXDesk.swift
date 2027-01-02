import Foundation
import MarkITDownCore

/// What the desk needs of a compiler. Tests make one up.
protocol TeXCompiling: Sendable {
    /// Taken where a compile is asked for, so that a `stop` ends it even before it has begun.
    func ticket() -> TeXCompiler.Ticket
    func compile(texts: [FileID: Data], settings: TeXSettings, ticket: TeXCompiler.Ticket?, keeping: Set<URL>?,
                 mayDownload: Bool, first: @Sendable (TeXResult) -> Void) async -> TeXResult
    func stop()
    /// The names of jumps and errors, between TeX's copies and the project. See `TeXWorkFolder`.
    func texPath(of file: FileID) async -> String?
    func original(of path: String) async -> FileID?
}

extension TeXCompiling {
    func texPath(of file: FileID) async -> String? { nil }
    func original(of path: String) async -> FileID? { nil }
}

extension TeXCompiler: TeXCompiling {}

/// What there is to compile with on this Mac. Tests hide and replace the parts.
struct TeXTools {
    var findLive: @MainActor () -> TeXLive? = { TeXLive.find() }
    var tectonic = Tectonic.find()
    /// Nil: the app's own.
    var cache: TectonicCache?
}

/// The compile jobs of all windows: one for each main file that some view shows, and how many run side by side.
@MainActor final class TeXDesk {
    static let atOnce = 2
    /// How many projects that no view shows keep their PDF for the next look.
    static let mostKept = 4

    /// Something about a job is another thing now: its phase, its problems or its PDF.
    var onChange: (TeXJob) -> Void = { _ in }
    let documents: DocumentController
    let clock: DocumentClock
    let settings: @MainActor (FileID) -> TeXSettings
    let home: URL
    /// The owner's answer about Tectonic's downloads. Nil: not asked.
    let mayDownload: @MainActor () -> Bool?
    private var allowed: Bool?
    private let tectonic: Tectonic?
    /// One for the app.
    private let cache: TectonicCache
    var hasTectonic: Bool { tectonic != nil }
    var hasTeXLive: Bool { live != nil }

    private let chosen: @MainActor (FileID) -> FileID?
    /// Nil but in tests.
    private let makeCompiler: (@MainActor (TeXProject) throws -> any TeXCompiling)?
    private let support: URL, userTree: URL?
    private var finder: TeXFinder
    private var live: TeXLive?
    private let findLive: @MainActor () -> TeXLive?
    /// Oldest first. Nothing runs for these.
    private var kept: [(main: FileID, job: TeXJob.Kept)] = []
    private var jobs: [FileID: TeXJob] = [:]
    private var readers: [(main: FileID, room: TeXReadingRoom)] = []
    /// Which job each view uses.
    private var views: [ObjectIdentifier: FileID] = [:]
    /// Kept after their jobs: a work folder takes one compile at a time, and one that was ended may still be at it.
    private var compilers: [String: any TeXCompiling] = [:]
    private var waiting: [TeXJob] = []
    private var running = 0

    /// `support` is the app's own folder; TeX's work goes in `TeX` below it. `chosen` is the main file the owner
    /// picked for a file.
    init(support: URL, live: TeXLive?, userTree: URL?, documents: DocumentController,
         settings: @escaping @MainActor (FileID) -> TeXSettings,
         chosen: @escaping @MainActor (FileID) -> FileID? = { _ in nil },
         home: URL = FileManager.default.homeDirectoryForCurrentUser, clock: DocumentClock = DocumentClock(),
         find: @escaping @MainActor () -> TeXLive? = { TeXLive.find() },
         mayDownload: @escaping @MainActor () -> Bool? = { nil },
         tectonic: Tectonic? = Tectonic.find(), cache: TectonicCache? = nil,
         compiler: (@MainActor (TeXProject) throws -> any TeXCompiling)? = nil) {
        self.documents = documents
        self.settings = settings
        self.chosen = chosen
        self.home = home
        self.clock = clock
        finder = TeXFinder(home: home)
        self.live = live
        findLive = find
        makeCompiler = compiler
        self.mayDownload = mayDownload
        allowed = mayDownload()
        self.tectonic = tectonic
        self.cache = cache ?? TectonicCache(folder: support.appending(path: "TeX/Tectonic", directoryHint: .isDirectory))
        (self.support, self.userTree) = (support, userTree)
    }

    /// Finds the project of `file`, off the main thread. The view counts as a user of the job until it lets go.
    func project(of file: FileID, in folder: URL) async -> TeXMain {
        let texts = await documents.unsavedTexts(below: folder)
        let chosen = chosen(file)
        let (found, used) = await Task.detached(priority: .userInitiated) { [finder] in
            var finder = finder
            let found = finder.main(of: file, in: folder, chosen: chosen, texts: texts)
            return (found, finder)
        }.value
        finder = used
        return found
    }

    /// One for each project, so that no two read it at once. The last few are kept.
    func reader(for main: FileID) -> TeXReadingRoom {
        if let found = readers.firstIndex(where: { $0.main == main }) { return readers[found].room }
        let room = TeXReadingRoom()
        readers.append((main, room))
        if readers.count > Self.mostKept { readers.removeFirst() }
        return room
    }

    /// A view shows `main` now, and no other job. The first one to do so starts a compile, unless compiling is by hand.
    func use(_ main: FileID, by view: AnyObject) -> TeXJob {
        let id = ObjectIdentifier(view)
        if views[id] != main { letGo(view) }
        views[id] = main
        if let job = jobs[main] {
            job.users.insert(id)
            return job
        }
        let job = TeXJob(main: main, desk: self)
        jobs[main] = job
        job.users.insert(id)
        if let found = kept.firstIndex(where: { $0.main == main }) { job.restore(kept.remove(at: found).job) }
        // By hand it isn't compiled again, and another program may have been at its files.
        if job.settings.trigger != .byHand { job.compile() } else { job.look() }
        return job
    }

    /// The view shows no PDF any more. With the last one the job ends, and its compile with it. The PDF of the last
    /// few stays; one that drops off is no longer named to its compiler, whose next compile removes its files.
    func letGo(_ view: AnyObject) {
        let id = ObjectIdentifier(view)
        guard let main = views.removeValue(forKey: id), let job = jobs[main] else { return }
        job.users.remove(id)
        guard job.users.isEmpty else { return }
        jobs[main] = nil
        if let state = job.kept {
            kept.append((main, state))
            if kept.count > Self.mostKept { kept.removeFirst() }
        }
        job.end()
    }

    func edited(_ file: FileID) {
        jobs.values.forEach { $0.edited(file) }
        for index in kept.indices { kept[index].job.edited(file) }
    }

    /// TeX Live may have been installed since a compile did without it. Not while one runs, as the new compiler
    /// would write into its work folder.
    func lookForTeXLive() {
        guard live == nil, running == 0 else { return }
        let without = jobs.values.filter {
            $0.last?.failure == .noTeXLive || $0.last?.engine == .tectonic && $0.settings.engine == nil
        }
        guard !without.isEmpty, let found = findLive() else { return }
        live = found
        // All of them were made without it.
        compilers = [:]
        jobs.values.forEach { $0.forgetCompiler() }
        without.forEach { $0.compile() }
    }

    func saved(_ file: FileID) { jobs.values.forEach { $0.saved(file) } }

    /// Something below `root`, or `root` itself, may have changed on the disk.
    func filesChanged(below root: FileID) {
        for job in jobs.values {
            let folder = FileID(job.project.root)
            if folder == root || folder.isBelow(root) || root.isBelow(folder) { job.look() }
        }
    }

    /// The settings, the answer about downloads among them.
    func settingsChanged() {
        jobs.values.forEach { $0.takeSettings() }
        let now = mayDownload()
        guard now != allowed else { return }
        allowed = now
        jobs.values.forEach { $0.consentChanged() }
    }

    /// As the app ends: every group of TeX's processes is killed before this returns.
    func stopAll() {
        waiting = []
        jobs.values.forEach { $0.end() }
        jobs = [:]
        views = [:]
        kept = []
        compilers.values.forEach { $0.stop() }
    }

    // MARK: - For the jobs

    func compiler(for project: TeXProject) throws -> any TeXCompiling {
        let key = Self.key(project)
        if let made = compilers[key] { return made }
        let made = try makeCompiler?(project)
            ?? TeXCompiler(live: live, work: try TeXWorkFolder(for: project, in: support), project: project,
                           support: support, userTree: userTree, tectonic: tectonic, cache: cache,
                           progress: { [weak self] done, total in
                               Task { @MainActor in self?.fetched(done, of: total, for: key) }
                           })
        compilers[key] = made
        return made
    }

    private static func key(_ project: TeXProject) -> String { project.root.path + "\0" + project.main.path }

    private func fetched(_ done: Int, of total: Int, for key: String) {
        jobs.values.filter { Self.key($0.project) == key }.forEach { $0.fetched(done, of: total) }
    }

    /// `begin` is called when fewer than `atOnce` compiles run.
    func start(_ job: TeXJob) {
        guard !isWaiting(job) else { return }
        waiting.append(job)
        next()
        if isWaiting(job) { job.queued() }
    }

    func isWaiting(_ job: TeXJob) -> Bool { waiting.contains { $0 === job } }

    func drop(_ job: TeXJob) { waiting.removeAll { $0 === job } }

    /// A compile is over.
    func done() {
        running -= 1
        next()
    }

    private func next() {
        while running < Self.atOnce, !waiting.isEmpty {
            let job = waiting.removeFirst()
            if job.begin() { running += 1 }
        }
    }
}
