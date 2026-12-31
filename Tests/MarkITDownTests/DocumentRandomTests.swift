import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

/// Many orders of everything that can happen to open files, at once and with pauses in between. Whatever was typed is
/// in the page, in the file, or in a copy, unless the owner threw it away. The threads are real, so a seed repeats the
/// steps but not always their exact timing. `MARKITDOWN_SEEDS=500-2000` runs others.
@MainActor @Test(.timeLimit(.minutes(10))) func noOrderOfEventsLosesText() async throws {
    let range = (ProcessInfo.processInfo.environment["MARKITDOWN_SEEDS"] ?? "").split(separator: "-").compactMap { UInt64($0) }
    var seeds = (range.count == 2 ? range[0]...range[1] : 1...12).makeIterator()
    let workers = (0..<12).map { _ in
        Task { @MainActor in
            while let seed = seeds.next() {
                let world = try World(seed)
                await world.run()
                guard let fault = world.faults.first else { continue }
                Issue.record("seed \(seed): \(fault)\n\(world.log.suffix(200).joined(separator: "\n"))")
            }
        }
    }
    for worker in workers { try await worker.value }
}

private struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// For the threads that write.
private final class Luck: @unchecked Sendable {
    private let lock = NSLock()
    private var dice: Dice
    private var _failures = 0

    init(_ seed: UInt64) { dice = Dice(state: seed) }

    /// How many of a hundred writes fail, half of them after the file was replaced.
    var failures: Int {
        get { lock.withLock { _failures } }
        set { lock.withLock { _failures = newValue } }
    }

    func roll(_ sides: Int) -> Int { lock.withLock { Int.random(in: 0..<sides, using: &dice) } }
}

/// The marks in a text: `<7>` was typed by the owner, `[8]` written by another program.
private func marks(_ text: String?, _ open: Character = "<") -> Set<Int> {
    Set((text ?? "").split(separator: open).compactMap { Int($0.prefix { $0.isNumber }) })
}

@MainActor private final class World {
    /// One file, and what must be true of it.
    final class Paper {
        var id: FileID
        /// The typed marks nobody has thrown away.
        var typed: Set<Int> = []
        /// Where each was typed, and the version that made. A page that starts again counts anew.
        var origins: [Int: (shown: FakePage.Shown, version: Int)] = [:]
        /// What another program wrote last, until the owner chooses his own text over it.
        var theirs: Int?
        /// Counts everything after which a save may rightly leave a mark out, and how many such things go on now.
        var disturbed = 0, disturbing = 0
        var isMoving = false, closings = 0

        init(_ id: FileID) { self.id = id }

        @MainActor func disturb(_ work: () async -> Void) async {
            disturbed += 1
            disturbing += 1
            await work()
            disturbing -= 1
        }
    }

    private(set) var faults: [String] = [], log: [String] = []
    private let desk: Desk, luck: Luck
    private var controller: DocumentController, page: FakePage
    private var papers: [Paper] = []
    private var dice: Dice
    private var count = 0, running: [Task<Void, Never>] = [], restoring = 0
    private var isSilent = false
    /// The records of earlier runs without an answer yet.
    private var waiting: [String: String] = [:]

    init(_ seed: UInt64) throws {
        dice = Dice(state: seed)
        desk = try Desk()
        luck = Luck(seed ^ 77)
        (controller, page) = (desk.makeController(), FakePage())
        desk.disk.before = { [luck] _ in
            usleep(UInt32(luck.roll(4) * 500))
            if luck.roll(200) < luck.failures { throw DocumentError.writeFailed("before") }
        }
        desk.disk.after = { [luck] in
            if luck.roll(200) < luck.failures { throw DocumentError.writeFailed("after") }
        }
        preparePage()
    }

    private func roll(_ sides: Int) -> Int { Int.random(in: 0..<sides, using: &dice) }
    private func start(_ work: @escaping @MainActor () async -> Void) { running.append(Task { await work() }) }
    private func say(_ line: String) { log.append(line) }
    private func shown(_ paper: Paper) -> String? { page.files[paper.id].map { String(decoding: $0.text, as: UTF16.self) } }

    private func preparePage() {
        for name in ["flush", "reload", "setReadOnly", "view", "close", "open"] {
            page.during[name] = { [unowned self] in
                if name == "flush", isSilent { throw EditorBridge.Failure.noAnswer }
                switch roll(4) {
                case 0: break
                case 1: await Task.yield()
                default: try await Task.sleep(for: .microseconds(300 * (1 + roll(6))))
                }
            }
        }
    }

    func run() async {
        for index in 0..<3 {
            count += 1
            guard let id = try? desk.file("f\(index).md", "[\(count)]\nbody") else { return faults.append("no file") }
            let paper = Paper(id)
            paper.theirs = count
            papers.append(paper)
            await controller.open(id, in: page)
        }
        for round in 0..<3 {
            luck.failures = [0, 16, 8][round]
            for _ in 0..<50 where faults.isEmpty {
                step(papers[roll(papers.count)])
                switch roll(5) {
                case 0: await Task.yield()
                case 1, 2: try? await Task.sleep(for: .microseconds(400 * (1 + roll(8))))
                default: break
                }
            }
            luck.failures = 0
            await check()
            guard faults.isEmpty else { return }
            await dieAndStartAgain()
            await check()
            guard faults.isEmpty else { return }
        }
    }

    // MARK: - What can happen

    private func step(_ paper: Paper) {
        let name = paper.id.url.lastPathComponent
        switch roll(100) {
        case 0..<32: type(in: paper)
        case 32..<36:
            guard let shown = page.files[paper.id], !shown.view.readOnly, let text = self.shown(paper), text.hasPrefix("<"),
                  let end = text.firstIndex(of: ">"), let mark = Int(text[..<end].dropFirst()) else { return }
            say("undo <\(mark)> in \(name)")
            paper.typed.remove(mark)
            paper.disturbed += 1
            page.replace(0, text[...end].utf16.count, with: "", in: paper.id)
        case 36..<50: save(paper)
        case 50..<56:
            guard !paper.isMoving else { return }
            count += 1
            say("another program writes [\(count)] to \(name)")
            let options: Data.WritingOptions = roll(2) == 0 ? .atomic : [], text = Data("[\(count)]\nbody".utf8)
            outside(paper) { try? text.write(to: paper.id.url, options: options) }
            paper.theirs = count
        case 56..<58:
            guard !paper.isMoving else { return }
            say("another program deletes \(name)")
            outside(paper) { unlink(paper.id.path) }
            paper.theirs = nil
        case 58..<65:
            say("news of \(name)")
            start { [self] in await controller.fileChangedOnDisk(paper.id) }
        case 65..<70:
            guard controller.status(paper.id) == .conflict else { return }
            say("keep mine: \(name)")
            paper.theirs = nil
            controller.keepMine(paper.id)
        case 70..<74: reload(paper)
        case 74..<77: moveInApp(paper)
        case 77..<80: moveOutside(paper)
        case 80..<86: close(paper)
        case 86..<88: open(paper)
        case 88..<90:
            guard !page.hasEnded else { return }
            say("the page crashes")
            // In the middle of a move the page may know a file by its new name already.
            let lost = page.files.values.flatMap(\.onTheirWay).reduce(into: Set<Int>()) { $0.formUnion(marks($1.edit.insert)) }
            for paper in papers {
                paper.typed.subtract(lost)
                paper.disturbed += 1
            }
            page.crash()
            // The new one answers.
            isSilent = false
            startRestoring()
        case 90:
            // One that does not answer would rightly lose what it has not told.
            guard !isSilent, !page.hasEnded else { return }
            say("the page starts afresh")
            startRestoring()
        case 91: controller.savesAutomatically.toggle()
        case 92: page.isSlow.toggle()
        case 93:
            guard restoring == 0 else { return }
            isSilent.toggle()
            say(isSilent ? "the page is silent" : "the page answers")
        case 94..<97: answer()
        default:
            let seconds = [0.5, 2.1, 5.1][roll(3)]
            say("\(seconds) s pass")
            desk.time += seconds
        }
    }

    private func type(in paper: Paper) {
        guard let shown = page.files[paper.id], !shown.view.readOnly else { return }
        count += 1
        say("type <\(count)> in \(paper.id.url.lastPathComponent)")
        paper.typed.insert(count)
        page.type("<\(count)>", in: paper.id)
        paper.origins[count] = (shown, shown.version)
    }

    /// The typed marks the other program destroys are not our loss.
    private func outside(_ paper: Paper, _ work: () -> Void) {
        paper.disturbed += 1
        desk.disk.turn.withLock {
            paper.typed.subtract(marks(desk.onDisk(paper.id)))
            work()
        }
    }

    private func save(_ paper: Paper) {
        let name = paper.id.url.lastPathComponent, before = paper.typed
        let disturbed = paper.disturbing == 0 ? paper.disturbed : -1
        say("save \(name)")
        start { [self] in
            do {
                try await controller.save(paper.id)
                say("  saved \(name)")
                if paper.disturbed == disturbed, !before.isSubset(of: marks(desk.onDisk(paper.id))) {
                    faults.append("saving \(name) went well, but the file lacks some of \(before)")
                }
            } catch { say("  save \(name): \(error)") }
        }
    }

    private func reload(_ paper: Paper) {
        guard controller.status(paper.id) == .conflict else { return }
        let name = paper.id.url.lastPathComponent
        say("reload \(name)")
        start { [self] in await paper.disturb {
            do { try await controller.reload(paper.id) } catch { return say("  reload \(name): \(error)") }
            say("  reloaded \(name)")
            // What was typed after the page was last asked for its text is not what the owner gave up.
            let now = page.files[paper.id], there = marks(shown(paper))
            paper.typed = paper.typed.filter { mark in
                if there.contains(mark) { return true }
                guard let now, let origin = paper.origins[mark], origin.shown === now else { return false }
                return origin.version > now.flushed
            }
        } }
    }

    private func moveInApp(_ paper: Paper) {
        guard !paper.isMoving else { return }
        count += 1
        let old = paper.id, new = FileID(desk.folder.appending(path: "m\(count).md")), fails = roll(4) == 0
        say("move \(old.url.lastPathComponent) to \(new.url.lastPathComponent)\(fails ? ", which fails" : "")")
        paper.isMoving = true
        start { [self] in await paper.disturb {
            defer { paper.isMoving = false }
            do {
                try await controller.move(old.url, to: new.url) { [luck, desk] in
                    usleep(UInt32(luck.roll(5) * 500))
                    if fails { throw CancellationError() }
                    try desk.disk.turn.withLock { try FileManager.default.moveItem(at: old.url, to: new.url) }
                    usleep(UInt32(luck.roll(5) * 500))
                }
                paper.id = new
                say("  moved to \(new.url.lastPathComponent)")
            } catch { say("  move: \(error)") }
        } }
    }

    /// The news of it takes a while. A file saved and closed in between would rightly stay behind under the old name.
    private func moveOutside(_ paper: Paper) {
        guard !paper.isMoving, paper.closings == 0 else { return }
        count += 1
        let old = paper.id, new = FileID(desk.folder.appending(path: "o\(count).md"))
        guard desk.disk.turn.withLock({ rename(old.path, new.path) }) == 0 else { return }
        paper.disturbed += 1
        say("another program moves \(old.url.lastPathComponent) to \(new.url.lastPathComponent)")
        paper.isMoving = true
        start { [self] in await paper.disturb {
            defer { paper.isMoving = false }
            try? await Task.sleep(for: .microseconds(500 * roll(8)))
            do { try await controller.moved(old, to: new) } catch { faults.append("moved: \(error)") }
            paper.id = new
            say("  news of the move to \(new.url.lastPathComponent)")
        } }
    }

    private func close(_ paper: Paper) {
        guard !paper.isMoving else { return }
        let name = paper.id.url.lastPathComponent
        let choice: DocumentController.Choice? = [nil, .save, .save, .discard][roll(4)]
        say("close \(name), \(choice.map { "\($0)" } ?? "ask")")
        paper.closings += 1
        start { [self] in
            defer { paper.closings -= 1 }
            let work = { [self] in
                do { try await controller.close(paper.id, unsaved: choice) } catch { return say("  close \(name): \(error)") }
                say("  closed \(name)")
                // Opened again already, it may have new ones.
                if choice == .discard { paper.typed.formIntersection(marks(shown(paper))) }
            }
            if choice == .discard { await paper.disturb(work) } else { await work() }
        }
        if roll(2) == 0 { open(paper) }
    }

    private func open(_ paper: Paper) {
        guard !paper.isMoving else { return }
        say("open \(paper.id.url.lastPathComponent)")
        start { [self] in await controller.open(paper.id, in: page) }
    }

    private func startRestoring() {
        restoring += 1
        start { [self] in
            await restore()
            restoring -= 1
        }
    }

    private func restore() async {
        for _ in 0..<3 {
            do { return try await controller.restore(into: page, Set(papers.map(\.id))) } catch { say("  restore: \(error)") }
        }
    }

    private func answer() {
        let accepts = roll(3) > 0
        start { [self] in
            guard let record = await controller.recovered().first(where: { record in
                papers.contains { $0.id.url == record.url && !$0.isMoving }
            }) else { return }
            await answer(record, accepts: accepts)
        }
    }

    private func answer(_ record: RecoveryRecord, accepts: Bool) async {
        guard let paper = papers.first(where: { $0.id.url == record.url }), let name = record.name else { return }
        say("\(accepts ? "open" : "discard") recovered \(record.text.debugDescription)")
        guard accepts else {
            waiting[name] = nil
            return await controller.discardRecovered(record)
        }
        await paper.disturb {
            let disturbed = paper.disturbed, isAlone = paper.disturbing == 1
            do { try await controller.openRecovered(record, in: page) } catch { return say("  open recovered: \(error)") }
            waiting[name] = nil
            // Undone or overwritten by now, some of it may be gone again.
            let there = marks(shown(paper)), isAll = isAlone && paper.disturbed == disturbed
            paper.typed = paper.typed.intersection(there).union(isAll ? marks(record.text) : marks(record.text).intersection(there))
        }
    }

    // MARK: - What must be true

    private func check() async {
        while !running.isEmpty {
            let all = running
            running = []
            for task in all { await task.value }
        }
        if page.hasEnded { await restore() }
        let silent = await controller.settle()
        for paper in papers where (page.files[paper.id] != nil && isSilent) != silent.contains(paper.id) {
            faults.append("settling names \(silent.map(\.path)), and the page is \(isSilent ? "silent" : "answering")")
        }
        (controller.savesAutomatically, page.isSlow, isSilent) = (false, false, false)
        _ = await controller.settle()
        for paper in papers {
            await controller.open(paper.id, in: page)
            await controller.fileChangedOnDisk(paper.id)
        }

        let deadline = ContinuousClock.now + .seconds(5)
        var own: [RecoveryRecord] = [], pending: [RecoveryRecord] = [], unsaved: [FileID] = []
        repeat {
            desk.time += 3
            try? await Task.sleep(for: .milliseconds(4))
            pending = await desk.recovery.pending()
            own = pending.filter { waiting[$0.name ?? ""] == nil }
            unsaved = controller.unsaved()
        } while ContinuousClock.now < deadline && !(own.count == unsaved.count && papers.allSatisfy { paper in
            !unsaved.contains(paper.id) || own.contains { $0.url == paper.id.url && $0.text == shown(paper) }
        })

        for (name, text) in waiting where !pending.contains(where: { $0.name == name && $0.text == text }) {
            faults.append("the unanswered \(text.debugDescription) is gone")
        }
        if own.count != unsaved.count { faults.append("copies of \(own.map { "\($0.name ?? "") \($0.url.lastPathComponent) \($0.text)" }), unsaved \(unsaved.map(\.path)), waiting \(waiting)") }
        for paper in papers {
            let name = paper.id.url.lastPathComponent, shown = shown(paper), disk = desk.onDisk(paper.id)
            let status = controller.status(paper.id)
            let state = "\(name), \(status), shows \(shown.debugDescription), the disk has \(disk.debugDescription)"
            if !paper.typed.isSubset(of: marks(shown)) { faults.append("\(paper.typed.subtracting(marks(shown))) is gone: \(state)") }
            if status == .clean, disk != shown { faults.append("not clean: \(state)") }
            if let theirs = paper.theirs, !marks(disk, "[").contains(theirs) { faults.append("[\(theirs)] was overwritten: \(state)") }
            if unsaved.contains(paper.id), !own.contains(where: { $0.url == paper.id.url && $0.text == shown }) {
                faults.append("no copy of the text: \(state)")
            }
        }
    }

    private func dieAndStartAgain() async {
        say("the app dies")
        desk.endRun()
        // Returns when all copies before it are written.
        if let none = try? RecoveryRecord(url: desk.folder, buffer: TextBuffer(data: Data()), stamp: nil, date: Date()) {
            await controller.discardRecovered(none)
        }
        let left = await desk.recovery.pending().map(\.text).sorted()
        (controller, page) = (desk.makeController(), FakePage())
        preparePage()
        let records = await controller.recovered()
        if records.map(\.text).sorted() != left { faults.append("left \(left), but offered \(records.map(\.text))") }
        waiting = Dictionary(uniqueKeysWithValues: records.map { ($0.name ?? "", $0.text) })
        for paper in papers { paper.typed.formIntersection(marks(desk.onDisk(paper.id))) }
        for record in records where roll(2) == 0 { await answer(record, accepts: roll(4) > 0) }
        for paper in papers { await controller.open(paper.id, in: page) }
        say("the next run")
    }
}
