import Foundation
import MarkITDownCore

/// The single live copy of every open file, for all windows together. All text on its way to the disk passes here.
///
/// The mirror of a file is the truth about its text, whatever happens to the page. Whatever reads or writes a file
/// takes its turn on that file, so no two such things overlap; typing goes on meanwhile.
@MainActor final class DocumentController: DocumentPageObserver {
    /// `unreadable` comes with the reason, for the owner to read.
    enum Status: Equatable { case clean, changed, conflict, deleted, unreadable(String) }
    enum Choice { case save, discard }
    /// Writes the buffer over the version of the file with this stamp, or creates the file.
    typealias Writer = @Sendable (TextBuffer, URL, FileStamp?) throws -> FileStamp

    /// A file's status is another one now.
    var onChange: (FileID) -> Void = { _ in }
    /// Something went wrong that nobody waits for: saving by itself, or a copy for recovery.
    var onError: (FileID, DocumentFailure) -> Void = { _, _ in }
    /// A file's text is another one now, or what was typed in it was given up.
    var onEdit: (FileID) -> Void = { _ in }
    /// A file was written.
    var onSave: (FileID) -> Void = { _ in }
    var savesAutomatically = false {
        didSet { documents.values.forEach(saveLater) }
    }

    private var documents: [FileID: LiveDocument] = [:]
    /// Closed already, but their page is not done with them.
    private var leaving: [FileID: LiveDocument] = [:]
    private var documentsMade = 0
    private let clock: DocumentClock
    private let writeFile: Writer
    private let recovery: RecoveryStore
    /// What earlier runs left behind.
    private let leftBehind: Task<[RecoveryRecord], Never>
    private var settledRecords: Set<String> = []
    /// Copies are written and removed one after the other, in the order that was decided.
    private var recoveryWork: Task<(any Error)?, Never>?
    private var copiesFail = false
    private let pageEnds = NSMapTable<AnyObject, PageEnds>.weakToStrongObjects()

    /// Tests bring their own clock, and a writer that fails or takes its time.
    init(recovery: RecoveryStore, clock: DocumentClock = DocumentClock(),
         writeFile: @escaping Writer = { try DocumentFile.save($0, to: $1, replacing: $2) }) {
        self.recovery = recovery
        self.clock = clock
        self.writeFile = writeFile
        leftBehind = Task.detached { await recovery.leftBehind() }
    }

    // MARK: - Opening and closing

    /// Does nothing if the file is open already; `restore` moves it to another page. If it can't be read, its status
    /// says why, and `reload` tries again.
    func open(_ file: FileID, in page: any DocumentPage, view: ViewState = ViewState()) async {
        guard await stillOpen(file) == nil else { return }
        let document = add(file, page, view)
        await document.enter()
        defer { document.leave() }
        await readFirst(document)
    }

    /// The document of this file, once it is clear whether one that is being closed stays.
    private func stillOpen(_ file: FileID) async -> LiveDocument? {
        while let document = leaving[file] ?? documents[file] {
            if leaving[file] == nil, document.closings == 0 { return document }
            await document.enter()
            document.leave()
            await Task.yield()
        }
        return nil
    }

    private func add(_ file: FileID, _ page: any DocumentPage, _ view: ViewState) -> LiveDocument {
        page.documents = self
        documentsMade += 1
        let document = LiveDocument(file, page: page, view: view, number: documentsMade)
        documents[file] = document
        return document
    }

    /// Closes the file and returns its last reading place. Throws `.unsaved`, with the file still open, if text would
    /// be lost and there is no `choice`.
    @discardableResult
    func close(_ file: FileID, unsaved choice: Choice? = nil) async throws -> ViewState? {
        guard let document = documents[file] else { return nil }
        guard document.hasContents else {
            // Reading it may take a whole download, which nobody waits for any more.
            remove(document)
            return document.view
        }
        document.closings += 1
        defer { document.closings -= 1 }
        return try await alone(file) { document in
            do {
                try await prepareToLeave(document, whateverHappens: choice == .discard)
                if choice == .save, document.isUnsaved { try await write(document) }
                guard choice == .discard || !document.isUnsaved else { throw DocumentFailure.unsaved }
            } catch {
                await lockIfNeeded(document, always: true)
                throw error
            }
            await finish(document)
            _ = await recoveryWork?.value
            return document.view
        }
    }

    private func finish(_ document: LiveDocument) async {
        let file = document.file, isLost = document.isUnsaved
        remove(document)
        if isLost { onEdit(file) }
        // Before the wait: a copy made after it could be that of the same file opened again.
        forgetCopy(of: document)
        leaving[file] = document
        defer { leaving[file] = nil }
        // After an error the page keeps a file nobody knows. It can't report anything about it.
        if document.isInPage { try? await document.page?.close(file) }
    }

    private func remove(_ document: LiveDocument) {
        documents[document.file] = nil
        document.reading?.cancel()
        document.copying?.cancel()
        document.autosave?.cancel()
    }

    private func isOpen(_ document: LiveDocument) -> Bool { documents[document.file] === document }

    private func readFirst(_ document: LiveDocument) async {
        do {
            let found = try await loadCurrent(document)
            guard isOpen(document) else { return }
            document.mirror.replace(with: found.buffer, version: 0)
            document.hasContents = true
            take(found, for: document)
            try await show(document)
        } catch {
            document.problem = .unreadable((error as? DocumentFailure)?.localizedDescription ?? DocumentFailure.reason(error))
        }
        refresh(document)
    }

    /// Opens the file in its page. If the page ends meanwhile, `restore` does it again.
    private func show(_ document: LiveDocument) async throws {
        guard isOpen(document), !document.isInPage, let page = document.page, !page.hasEnded else { return }
        var view = document.view
        document.isLocked = document.lockReason != nil
        view.readOnly = document.isReadOnly || document.isLocked
        document.isInPage = true
        do {
            let kind = try JSONEncoder().encode(TextKind.kind(ofName: document.file.url.lastPathComponent))
            // The page knows files by ids only, so it gets no path until it has a use for one.
            try await page.open(document.file, document.mirror, kind: try JSONDecoder().decode(String.self, from: kind),
                                view: view, base: "")
        } catch {
            let ended = hasEnded(error, document)
            document.isInPage = false
            if !ended { throw DocumentFailure.page }
        }
        // Closed while the page was opening it.
        if !isOpen(document), document.isInPage { try? await page.close(document.file) }
    }

    // MARK: - Status

    /// `clean` for a file that is not open.
    func status(_ file: FileID) -> Status { documents[file]?.status ?? .clean }

    /// The open files whose text is not on the disk, all or those in `files`. Call `settle` first where that matters:
    /// the last key press may still be on its way.
    func unsaved(in files: Set<FileID>? = nil) -> [FileID] {
        documents.values.filter { $0.isUnsaved && files?.contains($0.file) ?? true }.map(\.file).sorted { $0.path < $1.path }
    }

    /// Waits until everything typed so far has arrived. Returns the files whose page did not answer: they may have
    /// text nobody has seen, so ask about them as about unsaved ones.
    func settle() async -> [FileID] {
        var silent: [FileID] = []
        for document in documents.values.sorted(by: { $0.number < $1.number }) where document.isInPage {
            do { try await alone(document.file) { try await flush($0) } } catch DocumentFailure.notOpen {} catch {
                silent.append(document.file)
            }
        }
        return silent
    }

    /// Why the owner can't type in this file, for a short note above it. Nil if they can, or chose Read Only.
    /// The text of an open file as it is now. Nil if it isn't open.
    func buffer(of file: FileID) -> TextBuffer? {
        documents[file].flatMap { $0.hasContents ? $0.mirror.buffer : nil }
    }

    /// What is typed and not saved below `root`, as the disk would get it. Taken now; encoded off the main thread.
    func unsavedTexts(below root: URL) async -> [FileID: Data] {
        let root = FileID(root)
        let buffers = documents.values.filter { $0.hasContents && $0.isUnsaved && $0.file.isBelow(root) }
            .map { ($0.file, $0.mirror.buffer) }
        guard !buffers.isEmpty else { return [:] }
        // A text its encoding can't hold is left out, and the file on the disk is compiled.
        return (try? await offMain {
            Dictionary(uniqueKeysWithValues: buffers.compactMap { file, buffer in
                (try? buffer.encoded()).map { (file, $0) }
            })
        }) ?? [:]
    }

    func readOnlyReason(_ file: FileID) -> String? { documents[file]?.lockReason }

    /// The owner's choice, View > Read Only. Throws if the file has to stay read-only.
    func setReadOnly(_ file: FileID, _ on: Bool) async throws {
        try await alone(file) { document in
            if !on, let reason = document.lockReason { throw DocumentFailure.readOnly(reason) }
            document.isReadOnly = on
            guard document.isInPage else { return }
            do { try await document.page?.setReadOnly(document.file, on) } catch {
                if !hasEnded(error, document) { throw DocumentFailure.page }
            }
        }
    }

    /// After every change to a document.
    private func refresh(_ document: LiveDocument) {
        document.compare()
        guard isOpen(document) else { return }
        if !document.isUnsaved {
            forgetCopy(of: document)
        } else if !document.hasCopy, document.firstUnsaved == nil {
            // Not always because of a key press: the file may have gone away.
            copyLater(document)
        }
        guard document.status != document.told else { return }
        document.told = document.status
        onChange(document.file)
    }

    // MARK: - Messages from the page

    func pageChanged(_ file: FileID) {
        guard let document = documents[file] else { return }
        onEdit(file)
        refresh(document)
        guard document.isUnsaved else { return document.firstUnsaved = nil }
        copyLater(document)
        saveLater(document)
    }

    func pageReported(_ view: ViewState, of file: FileID) {
        documents[file]?.view = view
        // The page also says so of files that are only locked.
        documents[file]?.view.readOnly = documents[file]?.isReadOnly ?? false
    }

    func pageMode(_ mode: ViewMode, of file: FileID) {
        documents[file]?.view.mode = mode
    }

    func pageEnded(_ page: any DocumentPage) {
        let ends = pageEnds.object(forKey: page) ?? PageEnds()
        ends.dates.append(clock.now())
        pageEnds.setObject(ends, forKey: page)
        for document in documents.values where document.page === page { document.isInPage = false }
    }

    /// WebKit may fail a call before it says that the page is gone.
    private func hasEnded(_ error: any Error, _ document: LiveDocument) -> Bool {
        error as? EditorBridge.Failure == .pageEnded || !document.isInPage
    }

    /// From here on the mirror has all that was typed so far. After a crash that is all there is.
    private func flush(_ document: LiveDocument) async throws {
        guard document.isInPage, let page = document.page else { return }
        do {
            let version = try await page.flush(document.file)
            guard document.mirror.version >= version else { throw DocumentFailure.page }
        } catch {
            if !hasEnded(error, document) { throw DocumentFailure.page }
        }
    }

    // MARK: - Saving

    /// Writes the file, unless its text is the saved one. Throws `.conflict` if the file on the disk is newer, and
    /// `.needsUTF8` if `saveAsUTF8` would help.
    func save(_ file: FileID) async throws {
        try await alone(file) { try await write($0) }
        _ = await recoveryWork?.value
    }

    func saveAsUTF8(_ file: FileID) async throws {
        try await alone(file) { document in
            guard document.hasContents else { return try await write(document) }
            var buffer = document.mirror.buffer
            guard buffer.isReversible else { throw DocumentFailure.readOnly(document.lockReason ?? "") }
            buffer.encoding = .utf8
            document.mirror.replace(with: buffer, version: document.mirror.version)
            refresh(document)
            try await write(document)
        }
        _ = await recoveryWork?.value
    }

    private func saveLater(_ document: LiveDocument) {
        document.autosave?.cancel()
        document.autosave = nil
        guard savesAutomatically, document.status == .changed else { return }
        document.autosave = Task {
            do { try await clock.sleep(2) } catch { return }
            guard !Task.isCancelled, savesAutomatically else { return }
            // Typing from now on must not cancel the save itself.
            document.autosave = nil
            do {
                try await alone(document.file) { document in
                    if document.status == .changed { try await write(document, mayRecreate: false) }
                }
            } catch {
                report(error, about: document)
            }
        }
    }

    private func write(_ document: LiveDocument, mayRecreate: Bool = true) async throws {
        try await flush(document)
        // More than once only if the file was gone, was moved meanwhile, or turned out to hold our own text.
        for _ in 0..<5 {
            switch document.problem {
            case .conflict: throw DocumentFailure.conflict
            case .unreadable(let reason): throw DocumentFailure.unreadable(reason)
            case .deleted where !mayRecreate: return
            case .deleted, nil: break
            }
            guard document.isUnsaved else { return }
            if try await writeOnce(document, mayRecreate: mayRecreate) { return }
        }
        throw DocumentFailure.notSaved("It keeps changing.")
    }

    /// Returns whether that settled it.
    private func writeOnce(_ document: LiveDocument, mayRecreate: Bool) async throws -> Bool {
        document.isWriting = true
        defer {
            document.isWriting = false
            refresh(document)
        }
        let file = document.file, buffer = document.mirror.buffer
        var stamp = document.stamp
        if case .deleted = document.problem { stamp = nil }
        // Some files can only be written in place, and a crash during that leaves a mix. If the copy fails, the owner
        // hears of it, but refusing to save as well would put the text in more danger, not less.
        await copy(document, buffer)
        do {
            let written = try await offMain { [writeFile, stamp] in try writeFile(buffer, file.url, stamp) }
            // The text may be in the file under its new name or under the old one, so the next round looks.
            guard document.file == file else {
                document.attempt = buffer
                return false
            }
            if document.saved?.encoding != buffer.encoding { document.encoding = nil }
            document.saved = buffer
            document.stamp = written
            document.problem = nil
            document.attempt = nil
            document.isAdrift = false
            document.isWritable = true
            onSave(file)
            return true
        } catch {
            // This says nothing about the new place.
            guard document.file == file else {
                document.attempt = buffer
                return false
            }
            switch error as? DocumentError {
            case .changedOnDisk:
                await compareWithDisk(document)
                return false
            case .deleted:
                document.problem = .deleted
                document.isAdrift = true
                return false
            case .writeFailed:
                document.attempt = buffer
            case .codec(.unencodable(let character)):
                throw DocumentFailure.needsUTF8("“\(character)” does not exist in this file’s encoding.")
            case .codec(.wouldBeReadDifferently):
                throw DocumentFailure.needsUTF8("In this file’s encoding the text would look different when opened again.")
            case .codec:
                throw DocumentFailure.readOnly(document.lockReason ?? DocumentFailure.reason(error))
            default: break
            }
            throw DocumentFailure.notSaved(DocumentFailure.reason(error))
        }
    }

    // MARK: - Changes by other programs

    /// To be called whenever something may have happened to the file; our own saves are recognized.
    func fileChangedOnDisk(_ file: FileID) async {
        // The only error is that it was closed.
        try? await alone(file) { document in
            guard document.hasContents else { return await readFirst(document) }
            await compareWithDisk(document)
            do { try await show(document) } catch { report(error, about: document) }
        }
    }

    /// To be called with the folder of a `DiskWatcher` after any report, whatever paths that names: a moved folder is
    /// reported without its files, and a deleted file in the spelling the deletion used. An untouched file costs one
    /// look at its date.
    func diskChanged(below root: FileID) async {
        // Side by side, because one of them may be waiting for a download.
        let checks = documents.keys.filter { $0 == root || $0.isBelow(root) }.map { file in
            Task { await fileChangedOnDisk(file) }
        }
        for check in checks { await check.value }
    }

    /// Lets the next save overwrite the version of the file the owner was told about, and no newer one.
    func keepMine(_ file: FileID) {
        guard let document = documents[file], case .conflict(let disk) = document.problem else { return }
        take(disk, for: document)
        refresh(document)
        saveLater(document)
    }

    /// Reload throws away the text for what is on the disk. For an unreadable file this is Try Again, which keeps it.
    func reload(_ file: FileID) async throws {
        try await alone(file) { document in
            guard document.hasContents else { return await readFirst(document) }
            if case .unreadable = document.problem {
                await compareWithDisk(document)
                try await show(document)
            } else {
                try await readAgain(document, discarding: true) { try await self.loadCurrent(document) }
            }
        }
    }

    /// Reads the file anew in another encoding. Throws `.unsaved` if that would lose text, unless `discarding`.
    func reopen(_ file: FileID, as encoding: FileEncoding, discarding: Bool = false) async throws {
        try await alone(file) { document in
            guard document.hasContents else {
                document.encoding = encoding
                return await readFirst(document)
            }
            try await readAgain(document, discarding: discarding) { try await self.load(document, as: encoding) }
            document.encoding = encoding
        }
    }

    private func readAgain(
        _ document: LiveDocument, discarding: Bool, _ load: () async throws -> DiskVersion
    ) async throws {
        try await flush(document)
        // What is typed from now on is in no copy, and is not what the owner agreed to lose. It ends this.
        let version = document.mirror.version
        if document.isUnsaved {
            guard discarding else { throw DocumentFailure.unsaved }
            if let error = await copy(document, document.mirror.buffer) { throw error }
        }
        let found: DiskVersion
        do { found = try await load() } catch DocumentError.codec {
            throw DocumentFailure.wrongEncoding
        } catch {
            missed(document, error)
            throw DocumentFailure.unreadable(DocumentFailure.reason(error))
        }
        guard try await replaceText(of: document, with: found.buffer, ifStill: version) else {
            throw DocumentFailure.unsaved
        }
        take(found, for: document)
        refresh(document)
        await lockIfNeeded(document)
    }

    /// Finds out what the file on the disk means for the document, and follows it if nothing is lost by that.
    private func compareWithDisk(_ document: LiveDocument) async {
        if document.saved != nil, let stamp = document.stamp {
            let file = document.file
            let (isCurrent, isWritable) = (try? await offMain {
                (stamp.isCurrent(at: file.url), FileManager.default.isWritableFile(atPath: file.path))
            }) ?? (false, false)
            if isCurrent, document.file == file {
                document.problem = nil
                document.attempt = nil
                document.isAdrift = false
                document.isWritable = isWritable
                refresh(document)
                return await lockIfNeeded(document)
            }
        }
        let found: DiskVersion
        do { found = try await loadCurrent(document) } catch { return missed(document, error) }

        if found.stamp.sha256 == document.stamp?.sha256 {
            // Only touched, or replaced by an equal file. The buffer we have shares memory with the text.
            let known = document.saved ?? found.buffer
            take(DiskVersion(buffer: known, stamp: found.stamp, isWritable: found.isWritable), for: document)
        } else if let ours = await ownText(of: document, in: found) {
            take(DiskVersion(buffer: ours, stamp: found.stamp, isWritable: found.isWritable), for: document)
        } else {
            document.compare()
            // The version this decision is about: what is typed from now on makes the page refuse.
            let version = document.mirror.version
            do {
                if !document.isChanged,
                   try await replaceText(of: document, with: found.buffer, ifStill: version) {
                    take(found, for: document)
                } else {
                    document.problem = .conflict(found)
                }
            } catch {
                document.problem = .conflict(found)
                report(error, about: document)
            }
        }
        refresh(document)
        await lockIfNeeded(document)
    }

    /// The text of ours that the file holds: the present one, or that of a save which seemed to fail.
    private func ownText(of document: LiveDocument, in found: DiskVersion) async -> TextBuffer? {
        let candidates = [document.attempt, document.mirror.buffer].compactMap { $0 }
        return try? await offMain {
            candidates.first { (try? $0.encoded()).map(found.stamp.holds) ?? false }
        }
    }

    /// From now on the text is compared with this version of the file, and saving replaces no other.
    private func take(_ version: DiskVersion, for document: LiveDocument) {
        document.saved = version.buffer
        document.stamp = version.stamp
        document.isWritable = version.isWritable
        document.problem = nil
        document.attempt = nil
        document.isAdrift = false
    }

    private func missed(_ document: LiveDocument, _ error: any Error) {
        if error as? DocumentError == .deleted {
            document.problem = .deleted
            document.isAdrift = true
        } else {
            document.problem = .unreadable(DocumentFailure.reason(error))
        }
        refresh(document)
    }

    /// Puts text that did not come from the page into page and mirror. Returns false, with nothing changed, if the
    /// owner has typed since `version`.
    private func replaceText(of document: LiveDocument, with buffer: TextBuffer, ifStill version: Int) async throws -> Bool {
        if document.isInPage, let page = document.page {
            do {
                let isDone = try await page.reload(document.file, with: buffer, ifStill: version)
                if isDone { onEdit(document.file) }
                return isDone
            } catch {
                guard hasEnded(error, document) else { throw DocumentFailure.page }
                document.isInPage = false
            }
        }
        guard document.mirror.version == version else { return false }
        document.mirror.replace(with: buffer, version: version)
        onEdit(document.file)
        return true
    }

    private func lockIfNeeded(_ document: LiveDocument, always: Bool = false) async {
        let isLocked = document.lockReason != nil
        guard document.isInPage, always || isLocked != document.isLocked else { return }
        document.isLocked = isLocked
        do { try await document.page?.setReadOnly(document.file, document.isReadOnly || isLocked) } catch {
            if !hasEnded(error, document) { report(DocumentFailure.page, about: document) }
        }
    }

    /// Reads the file as it was read before, or by detection if that no longer works.
    private func loadCurrent(_ document: LiveDocument) async throws -> DiskVersion {
        do { return try await load(document, as: document.encoding) } catch DocumentError.codec {
            document.encoding = nil
            return try await load(document, as: nil)
        }
    }

    private func load(_ document: LiveDocument, as encoding: FileEncoding?) async throws -> DiskVersion {
        while true {
            let file = document.file, read = DiskRead()
            document.reading = read
            defer { document.reading = nil }
            do {
                let found = try await DiskVersion.load(file.url, as: encoding, read)
                if document.file == file { return found }
            } catch {
                // Moved meanwhile, so it was looked for in the wrong place.
                if document.file == file { throw error }
            }
        }
    }

    // MARK: - Moving

    /// Moves or renames a file or folder for the owner. `perform` does it on the disk, off the main thread, while no
    /// save and no comparison touches an open file it concerns. These keep their text, status, undo and recovery copy.
    ///
    /// Throws `.targetUnsaved`, before anything has happened, if a file with unsaved text is open at the new place.
    /// If `perform` throws, its error comes out, and the files stay open under their old names.
    func move<Value: Sendable>(
        _ old: URL, to new: URL, perform: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        // Files opened through a link are known by their real place, which stays.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: old.path)) != nil {
            return try await offMain(perform)
        }
        var value: Value?
        try await follow(FileID(old), to: FileID(new)) {
            value = try await offMain(perform)
            // In the disk's own spelling, which it had no chance to give before.
            return FileID(new)
        }
        return value!
    }

    /// Another program moved a file or folder. For the owner's own moves use `move`: in the time between a move and
    /// this call, a save may have made a file under the old name.
    ///
    /// The open files follow. One that does not hold what it held is a conflict. Throws `.targetUnsaved`, with nothing
    /// followed, if a file with unsaved text is open at the new place.
    func moved(_ old: FileID, to new: FileID) async throws {
        try await follow(old, to: new) { new }
    }

    /// `move` returns the new place.
    private func follow(_ old: FileID, to expected: FileID, _ move: () async throws -> FileID) async throws {
        // One without contents is still being read, which starts again by itself when the file has moved.
        let held = await enterAll {
            $0.hasContents && ($0.file == old || $0.file.isBelow(old) || $0.file == expected || $0.file.isBelow(expected))
        }
        let others: [LiveDocument]
        do {
            defer { held.forEach { $0.leave() } }
            others = try await follow(old, with: held, move)
        }
        // Whoever has the turn of one of these may be waiting for one that was held, so not before those are free.
        for document in others where isOpen(document) && document.hasContents { await fileChangedOnDisk(document.file) }
    }

    /// Returns the documents that moved without being held: they got their contents, or were opened, during the move.
    /// Must not wait for the turn of any document.
    private func follow(
        _ old: FileID, with held: [LiveDocument], _ move: () async throws -> FileID
    ) async throws -> [LiveDocument] {
        let isAt = { (file: FileID, place: FileID) in file == place || file.isBelow(place) }
        var atTarget = held.filter { isOpen($0) && !isAt($0.file, old) }
        let new: FileID
        do {
            for document in atTarget {
                try await prepareToLeave(document, whateverHappens: false)
                guard !document.isUnsaved else {
                    throw DocumentFailure.targetUnsaved(document.file.url.lastPathComponent)
                }
            }
            new = try await move()
            // Until none is left, because another file may be opened there during each wait.
            while let replaced = documents.keys.filter({ isAt($0, old) })
                .compactMap({ documents[$0.following(old, to: new)] }).first(where: { !isAt($0.file, old) }) {
                if !held.contains(where: { $0 === replaced }) {
                    // Opened just now.
                    atTarget.append(replaced)
                    try await prepareToLeave(replaced, whateverHappens: false)
                    guard isOpen(replaced) else { continue }
                    guard !replaced.isUnsaved else {
                        throw DocumentFailure.targetUnsaved(replaced.file.url.lastPathComponent)
                    }
                }
                await finish(replaced)
            }
        } catch {
            for document in atTarget where isOpen(document) { await lockIfNeeded(document, always: true) }
            for document in held where isOpen(document) { await compareWithDisk(document) }
            throw error
        }
        // Without a pause, so that nothing sees half of the move.
        let moving = documents.values.filter { isAt($0.file, old) }
        for document in moving where old != new { rename(document, to: document.file.following(old, to: new)) }

        for document in atTarget where isOpen(document) {
            await lockIfNeeded(document, always: true)
            await compareWithDisk(document)
        }
        let isHeld = { (document: LiveDocument) in held.contains { $0 === document } }
        for document in moving where isHeld(document) { await compareWithDisk(document) }
        return moving.filter { !isHeld($0) }
    }

    private func rename(_ document: LiveDocument, to file: FileID) {
        let from = document.file
        if document.isInPage {
            do { try document.page?.rename(from, to: file) } catch {
                let ended = hasEnded(error, document)
                // The page does not know the file, whatever we thought.
                document.isInPage = false
                if !ended { report(DocumentFailure.page, about: document) }
            }
        }
        documents[from] = nil
        documents[file] = document
        document.file = file
        // Until a comparison says that the new place holds the text.
        document.isAdrift = document.hasContents
        moveCopy(of: document, from: from)
        onChange(file)
    }

    /// Takes the turns of all these documents, whichever they are by then. In a fixed order, and giving all back
    /// before looking again, so that two of these never wait for each other.
    private func enterAll(_ isConcerned: (LiveDocument) -> Bool) async -> [LiveDocument] {
        while true {
            let wanted = documents.values.filter(isConcerned).sorted { $0.number < $1.number }
            for document in wanted { await document.enter() }
            if documents.values.allSatisfy({ document in
                !isConcerned(document) || wanted.contains { $0 === document }
            }) { return wanted }
            wanted.forEach { $0.leave() }
        }
    }

    // MARK: - After a crash of the page

    /// Loads the page again and opens the files in it, with the text, mode and reading place they had. The caller then
    /// shows one of them. Also moves files to another page, and starts a living page afresh.
    ///
    /// Throws `.pageKeepsEnding` after the second crash within ten seconds. Calling it once more tries again.
    func restore(into page: any DocumentPage, _ files: Set<FileID>) async throws {
        page.documents = self
        if let ends = pageEnds.object(forKey: page), ends.areTooMany {
            ends.dates = []
            throw DocumentFailure.pageKeepsEnding
        }
        let isStartedAgain = page.hasEnded
            || documents.values.contains { files.contains($0.file) && $0.page === page && $0.isInPage }
        // One still being read opens in the page by itself.
        let isConcerned = { (document: LiveDocument) in
            document.hasContents && (files.contains(document.file) || isStartedAgain && document.page === page)
        }
        var restored: [LiveDocument] = []
        while true {
            restored = await enterAll(isConcerned)
            for document in restored where isOpen(document) && (isStartedAgain || document.page !== page) {
                // A page that does not answer is started again all the same: nothing else helps it.
                try? await prepareToLeave(document, whateverHappens: true)
                guard document.page !== page else { continue }
                if document.isInPage { try? await document.page?.close(document.file) }
                document.isInPage = false
                document.page = page
            }
            // A file may have been opened in all this waiting. After this look there is none until the restart.
            if documents.values.allSatisfy({ document in
                !isConcerned(document) || restored.contains { $0 === document }
            }) { break }
            restored.forEach { $0.leave() }
        }
        defer { restored.forEach { $0.leave() } }
        if isStartedAgain {
            page.restart()
            for document in restored where document.page === page { document.isInPage = false }
        }
        var failure: (any Error)?
        for document in restored where isOpen(document) {
            do { try await show(document) } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }

    /// Stops typing, and gets the last text and reading place out of the page.
    private func prepareToLeave(_ document: LiveDocument, whateverHappens: Bool) async throws {
        guard document.isInPage, let page = document.page else { return }
        do {
            try await page.setReadOnly(document.file, true)
            try await flush(document)
            document.view = try await page.view(document.file)
            document.view.readOnly = document.isReadOnly
        } catch {
            if !hasEnded(error, document), !whateverHappens { throw DocumentFailure.page }
        }
    }

    // MARK: - Recovery

    /// Unsaved text earlier runs left behind, newest first, without what was opened or thrown away since. There may
    /// be several for one file. They stay on the disk until they are answered, whatever happens to the file.
    func recovered() async -> [RecoveryRecord] {
        await leftBehind.value.filter { !settledRecords.contains($0.name ?? "") }
    }

    /// Opens the file with the recovered text, as changed. If the file is not the one the text was typed into any
    /// more, that is a conflict. Throws `.unsaved` if the file is open with other unsaved text.
    func openRecovered(
        _ record: RecoveryRecord, in page: any DocumentPage, view: ViewState = ViewState()
    ) async throws {
        let file = FileID(record.url), buffer = TextBuffer(recovering: record)
        if let document = await stillOpen(file) {
            if document.hasContents {
                return try await alone(file) { document in
                    try await flush(document)
                    let version = document.mirror.version
                    guard !document.isUnsaved, try await replaceText(of: document, with: buffer, ifStill: version)
                    else { throw DocumentFailure.unsaved }
                    await adopt(record, in: document)
                }
            }
            // Open, but without any text: this text can take its place.
            remove(document)
        }
        let document = add(file, page, view)
        await document.enter()
        defer { document.leave() }
        document.mirror.replace(with: buffer, version: 0)
        document.hasContents = true
        await adopt(record, in: document)
        try await show(document)
    }

    /// The document has the record's text now. Finds out what the file has to do with it, and lets go of the record
    /// once the text is somewhere else on the disk.
    private func adopt(_ record: RecoveryRecord, in document: LiveDocument) async {
        document.saved = nil
        document.stamp = record.stamp
        document.encoding = if case .system = record.encoding { record.encoding } else { nil }
        document.compare()
        await compareWithDisk(document)
        // If this fails, the record is offered again. `copy` has said so, and tries again.
        if document.isUnsaved, await copy(document, document.mirror.buffer) != nil { return copyLater(document) }
        await settle(record)
    }

    /// The owner does not want this text.
    func discardRecovered(_ record: RecoveryRecord) async { await settle(record) }

    private func settle(_ record: RecoveryRecord) async {
        if let name = record.name { settledRecords.insert(name) }
        _ = await recoveryStep { await $0.remove(record) }.value
    }

    private func copyLater(_ document: LiveDocument) {
        document.lastTyped = clock.now()
        document.firstUnsaved = document.firstUnsaved ?? document.lastTyped
        guard document.copying == nil else { return }
        document.copying = Task {
            defer { document.copying = nil }
            while isOpen(document), let first = document.firstUnsaved, let last = document.lastTyped {
                let due = RecoveryTiming.nextWrite(firstUnsaved: first, lastTyped: last)
                let wait = due.timeIntervalSince(clock.now())
                if wait > 0 {
                    do { try await clock.sleep(wait) } catch { return }
                } else {
                    document.firstUnsaved = nil
                    if document.isUnsaved, await copy(document, document.mirror.buffer) != nil {
                        // It loops, and tries again in two seconds.
                        copyLater(document)
                    }
                }
            }
        }
    }

    /// Returns once the copy is on the disk, or why it is not.
    @discardableResult
    private func copy(_ document: LiveDocument, _ buffer: TextBuffer) async -> DocumentFailure? {
        // Such a file is read-only, so there is nothing to lose, and its copy could not bring back its bytes.
        guard buffer.isReversible else { return nil }
        let url = document.file.url, stamp = document.stamp, hadCopy = document.hasCopy
        document.hasCopy = true
        let error = await recoveryStep {
            try await $0.stash(RecoveryRecord(url: url, buffer: buffer, stamp: stamp, date: Date()))
        }.value
        guard let error else {
            copiesFail = false
            return nil
        }
        if !hadCopy { document.hasCopy = false }
        let failure = DocumentFailure.noCopy(DocumentFailure.reason(error))
        // Once, and not again every few seconds.
        if !copiesFail { onError(document.file, failure) }
        copiesFail = true
        return failure
    }

    private func forgetCopy(of document: LiveDocument) {
        guard document.hasCopy else { return }
        document.hasCopy = false
        let url = document.file.url
        recoveryStep { await $0.clear(url) }
    }

    private func moveCopy(of document: LiveDocument, from old: FileID) {
        guard document.hasCopy else { return }
        let url = document.file.url, buffer = document.mirror.buffer, stamp = document.stamp
        let step = recoveryStep {
            // In this order, so that there is a copy at any time.
            try await $0.stash(RecoveryRecord(url: url, buffer: buffer, stamp: stamp, date: Date()))
            await $0.clear(old.url)
        }
        Task {
            if let error = await step.value { report(DocumentFailure.noCopy(DocumentFailure.reason(error)), about: document) }
        }
    }

    @discardableResult
    private func recoveryStep(
        _ work: @escaping @Sendable (RecoveryStore) async throws -> Void
    ) -> Task<(any Error)?, Never> {
        let step = Task.detached { [recovery, recoveryWork] () -> (any Error)? in
            _ = await recoveryWork?.value
            do { try await work(recovery) } catch { return error }
            return nil
        }
        recoveryWork = step
        return step
    }

    // MARK: -

    /// Runs `work` when nothing else is being done with the file.
    private func alone<Value>(_ file: FileID, _ work: (LiveDocument) async throws -> Value) async throws -> Value {
        guard let document = documents[file] else { throw DocumentFailure.notOpen }
        await document.enter()
        defer { document.leave() }
        guard isOpen(document) else { throw DocumentFailure.notOpen }
        return try await work(document)
    }

    private func report(_ error: any Error, about document: LiveDocument) {
        onError(document.file, error as? DocumentFailure ?? .notSaved(DocumentFailure.reason(error)))
    }
}

/// When a page has ended on its own.
private final class PageEnds {
    var dates: [Date] = []

    var areTooMany: Bool {
        dates.count > 1 && dates[dates.count - 1].timeIntervalSince(dates[dates.count - 2]) <= 10
    }
}
