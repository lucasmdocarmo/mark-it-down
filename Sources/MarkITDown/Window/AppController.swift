import AppKit
import MarkITDownCore

/// Joins the windows, the session and the documents.
///
/// `session` is the only record of what is open. A window shows it and reports what the owner does; whatever changes it
/// goes through here, and then every window shows it again. Documents leave through `close` alone, which asks first.
@MainActor final class AppController {
    private(set) var session: AppSession { didSet { saveSoon() } }
    /// Nil in tests, which leave nothing behind.
    private let store: SessionStore?
    private var saving: Task<Void, Never>?
    /// One after the other, or an older session could be written last.
    private let saver = DispatchQueue(label: "local.markitdown.session", qos: .utility)
    private var hasHadWindows = false, hasFailedToSave = false
    let documents: DocumentController
    let outside: Outside
    private(set) var windows: [UUID: WindowController] = [:]
    private(set) var start: StartWindowController?
    /// While New From Template asks for a name or a place.
    var isMakingProject = false
    /// Files on their way to another window, and files that are being closed for good. No page may open them meanwhile.
    var inTransit: Set<FileID> { moving.union(ending) }
    private var moving: Set<FileID> = []
    private var ending: Set<FileID> = []
    /// Windows in which something is being closed. The next one waits, or it would ask the same again.
    private var turns: [UUID: Turns] = [:]
    private(set) var isQuitting = false
    /// How often each file was typed in. An answer to give up its text is good for that text only.
    private var edits: [FileID: Int] = [:]

    /// Where TeX's work goes, and the owner's own TeX tree. Nil: nothing is ever compiled.
    var texPlace: (support: URL, userTree: URL?)?
    var texTools = TeXTools()
    /// Nil until a TeX file is shown.
    private(set) var tex: TeXDesk?

    /// How long a page may take for an answer.
    let pageTimeout: Duration

    init(session: AppSession = AppSession(), documents: DocumentController, outside: Outside = .mac,
         pageTimeout: Duration = .seconds(10), store: SessionStore? = nil) {
        self.store = store
        self.pageTimeout = pageTimeout
        self.session = session
        self.documents = documents
        self.outside = outside
        documents.savesAutomatically = session.preferences.autosave
        documents.onChange = { [unowned self] in documentChanged($0) }
        documents.onError = { [unowned self] file, error in
            outside.tell("“\(file.url.lastPathComponent)”: \(error.localizedDescription)", window(of: file))
        }
    }

    /// Made on first use, so that TeX costs nothing to those who have none.
    func texDesk() -> TeXDesk? {
        if let tex { return tex }
        guard let texPlace else { return nil }
        let desk = TeXDesk(
            support: texPlace.support, live: texTools.findLive(), userTree: texPlace.userTree, documents: documents,
            settings: { [unowned self] in session.texProjects[$0] ?? TeXSettings() },
            chosen: { [unowned self] in session.texMains[$0] },
            find: texTools.findLive, mayDownload: { [unowned self] in session.preferences.tectonicMayDownload },
            tectonic: texTools.tectonic, cache: texTools.cache)
        desk.onChange = { [unowned self] job in
            windows.values.forEach { $0.texChanged(job) }
        }
        documents.onEdit = { [weak desk, unowned self] file in
            desk?.edited(file)
            windows.values.forEach { $0.texEdited(file) }
        }
        documents.onSave = { [weak desk, unowned self] file in
            desk?.saved(file)
            windows.values.forEach { $0.texEdited(file) }
        }
        tex = desk
        return desk
    }

    /// The windows of the session, or the start page when there are none.
    func showWindows() {
        let all = session.windows, others = Set(all.flatMap(\.panes))
        func use(_ first: WindowState) -> Int { all.firstIndex { $0.id == first.id || first.panes.contains($0.id) } ?? 0 }
        // The one used last is shown last, and so in front.
        for first in all.filter({ !others.contains($0.id) }).sorted(by: { use($0) > use($1) }) where windows[first.id] == nil {
            show(first)
            for id in first.panes.prefix(PaneView.most - 1) { showPane(id, in: first.id) }
            // More than fit, which only a changed file can ask for, become windows.
            first.panes.dropFirst(PaneView.most - 1).compactMap(state).forEach(show)
            if let last = windows[all[use(first)].id] { last.panes.focus(last) }
        }
        if windows.isEmpty { showStart() }
    }

    func showStart() {
        if start == nil { start = StartWindowController(app: self) }
        if let window = start?.window { outside.bringForward(window) }
    }

    func closeStart() {
        start?.close()
        start = nil
    }

    // MARK: - The session

    func change(_ edit: (inout AppSession) -> Void) {
        let mains = session.texMains
        edit(&session)
        // A main file chosen in one pane counts for every pane that shows a file of that project.
        if session.texMains != mains { windows.values.forEach { $0.texAsked = nil } }
        tex?.settingsChanged()
        refresh()
    }

    private func refresh() { windows.values.forEach { $0.show() } }

    private func saveSoon() {
        guard store != nil, saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .seconds(2))
            saving = nil
            save()
        }
    }

    /// `now` waits for it, as the app ends.
    func save(now: Bool = false) {
        if !session.windows.isEmpty { hasHadWindows = true }
        // The app ends with its last window, and that one is to come back.
        guard let store, !session.windows.isEmpty || !hasHadWindows else { return }
        let session = session
        if now { return saver.sync { try? store.save(session) } }
        saver.async {
            do { try store.save(session) } catch {
                Task { @MainActor [weak self] in self?.failedToSave(error) }
            }
        }
    }

    /// Said once, not every two seconds.
    private func failedToSave(_ error: any Error) {
        guard !hasFailedToSave else { return }
        hasFailedToSave = true
        outside.tell("Your open windows can’t be remembered: \(error.localizedDescription)", nil)
    }

    /// A page has a file it was asked for, or could not get it.
    func fileArrived() { refresh() }

    func state(_ window: UUID) -> WindowState? { session.windows.first { $0.id == window } }

    func controller(of file: FileID) -> WindowController? { session.locate(file).flatMap { windows[$0.window] } }

    /// The open folder the file is shown from.
    func folder(of file: FileID) -> URL? { session.locate(file)?.folder.url }

    private func window(of file: FileID) -> NSWindow? {
        session.locate(file).flatMap { windows[$0.window]?.window } ?? windows[session.windows.first?.id ?? UUID()]?.window
    }

    private func documentChanged(_ file: FileID) {
        // Typing makes a tab permanent.
        if documents.status(file) == .changed, let window = session.locate(file)?.window, let state = state(window) {
            for folder in state.workspaces.keys { session.changeStrip(window, folder: folder) { $0.makePermanent(file) } }
        }
        windows.values.forEach { $0.documentChanged(file) }
        refresh()
    }

    /// What the page reports often, and what changes nothing in the other windows.
    func note(_ view: ViewState, of file: FileID) {
        guard let place = session.locate(file) else { return }
        session.setView(view, for: file, in: place.window, folder: place.folder)
        windows[place.window]?.showHeader()
    }

    func note(frame: NSRect, sidebarHidden: Bool?, sidebarWidth: CGFloat, of window: UUID) {
        session.setLayout(window, frame: frame, sidebarHidden: sidebarHidden, sidebarWidth: sidebarWidth)
    }

    /// One divider for the app, so every page takes it. Without a refresh, as it is told while it is dragged.
    func noteDivider(_ share: Double) {
        session.texDivider = share
        windows.values.forEach { $0.page.share = session.texDivider }
    }

    func noteEdit(of file: FileID) { edits[file, default: 0] += 1 }

    /// Without a refresh: the window did it itself.
    func use(_ window: UUID) { session.use(window) }

    // MARK: - Folders

    /// Shows a folder, in this window or a new one, if it is there. The disk may be slow, so it is asked elsewhere.
    func openFolder(_ url: URL, in window: UUID?, inNewWindow: Bool = false) {
        Task {
            let folder = try? await offMain { () -> FileID? in
                let folder = FileID((url as NSURL).filePathURL ?? url)
                return url.isFileURL && FolderMenu.isFolder(folder) ? folder : nil
            }
            guard let folder = folder ?? nil else {
                return outside.tell("The folder “\(url.lastPathComponent)” can’t be found.", window.flatMap { windows[$0]?.window })
            }
            openFolder(folder, in: inNewWindow ? nil : window)
        }
    }

    /// A saved folder that was moved: what the owner picked takes its place, name and all, and opens.
    func replaceSavedFolder(_ old: FileID, with url: URL, in window: UUID) {
        Task {
            guard let new = try? await offMain({ FileID((url as NSURL).filePathURL ?? url) }) else { return }
            // The same place is there again, say on a disk that is back: nothing to replace, and nothing to forget.
            if new != old {
                change {
                    $0.replaceFavorite(old, with: new)
                    // From the recent ones, too.
                    $0.forget(old)
                }
            }
            openFolder(new, in: window)
        }
    }

    func openFolder(_ folder: FileID, in window: UUID?) {
        guard let window, windows[window] != nil else {
            newWindow(folder: folder, frame: start?.window?.frame)
            return closeStart()
        }
        change { $0.switchFolder(window, to: folder.url) }
    }

    @discardableResult
    func newWindow(folder: FileID, frame: NSRect? = nil) -> UUID {
        let last = session.windows.first?.frame
        let id = session.newWindow(folder: folder.url)
        let frame = frame ?? last.flatMap { $0.isEmpty ? nil : $0.offsetBy(dx: 24, dy: -24) } ?? WindowController.firstFrame
        session.setLayout(id, frame: frame, sidebarHidden: nil, sidebarWidth: state(id)!.shownSidebarWidth)
        show(state(id)!)
        refresh()
        return id
    }

    private func show(_ state: WindowState) {
        let controller = WindowController(state, app: self)
        windows[state.id] = controller
        controller.show()
        if let window = controller.window { outside.bringForward(window) }
    }

    // MARK: - Tabs

    /// Opens the file in this window, or goes to the one it is open in.
    func open(_ file: FileID, permanent: Bool, in window: UUID) {
        if let place = session.locate(file), place.window != window { return go(to: file) }
        windows[window]?.picked = file
        changeTabs(window) { $0.open(file, permanent: permanent) }
    }

    /// Brings the file's tab to the front, whatever window and folder it is in.
    func go(to file: FileID) {
        guard let place = session.locate(file) else { return }
        windows[place.window]?.picked = file
        change {
            $0.switchFolder(place.window, to: place.folder.url)
            $0.changeStrip(place.window) { $0.select(file: file) }
        }
        guard let controller = windows[place.window] else { return }
        controller.panes.focus(controller)
        if let window = controller.window { outside.bringForward(window) }
    }

    /// Changes the tabs of the shown folder. If files leave the window by that, it happens once they are closed, and not
    /// at all if the owner cancels.
    func changeTabs(_ window: UUID, _ edit: @escaping (inout TabStrip) -> Void) {
        guard let folder = state(window)?.current else { return }
        if leaving(window, folder, edit).isEmpty {
            change { $0.changeStrip(window, folder: folder, edit) }
        } else {
            Task { await closeTabs(window, folder, edit) }
        }
    }

    /// The files no folder of the window would have a tab for any more.
    private func leaving(_ window: UUID, _ folder: FileID, _ edit: (inout TabStrip) -> Void) -> Set<FileID> {
        var after = session
        guard after.changeStrip(window, folder: folder, edit) else { return [] }
        return session.openFiles(in: window).subtracting(after.openFiles(in: window))
    }

    private func closeTabs(_ window: UUID, _ folder: FileID, _ edit: (inout TabStrip) -> Void) async {
        await inTurn(window) {
            // What was typed a moment ago can make a tab permanent, and then it stays.
            _ = await documents.settle()
            return await closing(window) { leaving(window, folder, edit) } then: {
                $0.changeStrip(window, folder: folder, edit)
            }
        }
    }

    /// Whether the window is gone now.
    @discardableResult
    func closeWindow(_ window: UUID) async -> Bool {
        let panes = windows[window]?.panes.panes.map(\.id) ?? []
        // The first pane has the sidebar, and the others don't stay without it.
        return await closeWindows(panes.first == window ? panes : [window])
    }

    /// With one question about all of them.
    private func closeWindows(_ ids: [UUID]) async -> Bool {
        guard let first = ids.first else { return false }
        // As it is before the last window goes.
        if ids.count == session.windows.count { save(now: true) }
        // In the same order as everywhere, or two could wait for each other for ever.
        return await inTurns(ids.sorted { $0.uuidString < $1.uuidString }[...]) {
            guard await closing(first, { ids.reduce(into: []) { $0.formUnion(session.openFiles(in: $1)) } }, then: {
                // So that the folder comes back with the tabs of all panes.
                for id in ids.dropFirst() {
                    $0.gather(id, into: first)
                    $0.closeWindow(id)
                }
                $0.closeWindow(first)
            }) else { return false }
            for id in ids.reversed() {
                windows.removeValue(forKey: id)?.end()
                turns[id] = nil
            }
            return true
        }
    }

    private func inTurns(_ ids: ArraySlice<UUID>, _ work: () async -> Bool) async -> Bool {
        guard let id = ids.first else { return await work() }
        return await inTurn(id) { await inTurns(ids.dropFirst(), work) }
    }

    // MARK: - Panes

    /// Shows this many panes in the window. New ones are empty, and the first of them is the one in use; the tabs of those
    /// that go move to the pane on their left.
    func split(_ window: UUID, into count: Int) {
        guard let panes = windows[window]?.panes, let host = panes.panes.first, (1...PaneView.most).contains(count) else { return }
        let old = panes.panes.count
        while panes.panes.count < count, let id = session.addPane(to: host.id, from: window) {
            showPane(id, in: host.id)
        }
        if count > old { panes.focus(panes.panes[old]) }
        refresh()
        let leaving = panes.panes.dropFirst(count).map(\.id)
        if !leaving.isEmpty { Task { for id in leaving.reversed() { await join(id) } } }
    }

    private func showPane(_ id: UUID, in first: UUID) {
        guard let host = windows[first], let state = state(id) else { return }
        windows[id] = WindowController(state, app: self, beside: host)
        windows[id]?.show()
    }

    /// Closes a pane. Its tabs go to the one on its left, with their text, saved or not.
    func join(_ window: UUID) async {
        guard let pane = windows[window], let i = pane.panes.panes.firstIndex(where: { $0 === pane }), i > 0 else { return }
        let other = pane.panes.panes[i - 1], files = session.openFiles(in: window)
        guard inTransit.isDisjoint(with: files), !isClosing(window), !isClosing(other.id) else { return NSSound.beep() }
        moving.formUnion(files)
        change { $0.gather(window, into: other.id) }
        // What fails here is tried once more when the file is shown, and said there.
        if !files.isEmpty { try? await documents.restore(into: other.bridge, files) }
        moving.subtract(files)
        refresh()
        let wasInUse = pane.panes.focused === pane
        await closeWindow(window)
        // Or the first pane would be in use, and the sidebar on its folder, with the tabs somewhere else.
        if wasInUse, windows[window] == nil { other.panes.focus(other) }
    }

    /// Closes the files and then changes the session. False, with everything as it was, if the owner cancels or a file
    /// can't be saved.
    ///
    /// Which files these are is asked for again and again, as others may come or go while the owner is thinking.
    private func closing(
        _ window: UUID, _ files: () -> Set<FileID>, then edit: (inout AppSession) -> Void
    ) async -> Bool {
        var given: GivenUp = [:]
        while true {
            guard await answered(&given, files, host: { windows[window]?.window }) else { return false }
            let leaving = files()
            switch await close(leaving, given) {
            case .closed where files().isSubset(of: leaving):
                // Nothing is waited for between the last look and the change.
                ending.subtract(leaving)
                change(edit)
                return true
            // Something was typed, or came in, since the last answer.
            case .closed, .changed:
                ending.subtract(leaving)
                refresh()
            case .failed(let error):
                ending.subtract(leaving)
                refresh()
                explain(error)
                return false
            }
        }
    }

    /// The files whose text the owner doesn't want, and what `edits` said when they were asked.
    private typealias GivenUp = [FileID: Int]
    private enum Closed { case closed, changed, failed(any Error) }

    /// What must be asked about before anything is closed, down to the last key. Nil means all files. A page that doesn't
    /// answer may have text nobody has seen, so it counts, too.
    private func unanswered(_ files: Set<FileID>?, _ given: GivenUp) async -> [FileID] {
        let silent = await documents.settle().filter { files?.contains($0) ?? true }
        return Set(silent).union(documents.unsaved(in: files)).filter { !isGivenUp($0, given) }.sorted { $0.path < $1.path }
    }

    private func isGivenUp(_ file: FileID, _ given: GivenUp) -> Bool { given[file] == edits[file, default: 0] }

    /// Asks until all text of the files is saved or given up, and only notes what is given up: at the next question the
    /// owner may still cancel.
    private func answered(_ given: inout GivenUp, _ files: () -> Set<FileID>?, host: () -> NSWindow?) async -> Bool {
        while true {
            let unsaved = await unanswered(files(), given)
            guard !unsaved.isEmpty else { return true }
            let now = edits
            switch await outside.ask(UnsavedQuestion(files: unsaved), host()) {
            case .cancel: return false
            case .save: guard await save(unsaved) else { return false }
            case .discard: for file in unsaved { given[file] = now[file, default: 0] }
            }
        }
    }

    /// The only place where documents are closed. What can refuse goes first; text that is given up goes last, all of it
    /// at once, and that can't fail. The files stay in `ending` for the caller.
    ///
    /// A clean file whose page hangs can't be closed. `leavingStuck` goes on without it.
    private func close(_ files: Set<FileID>, _ given: GivenUp, leavingStuck: Bool = false) async -> Closed {
        ending.formUnion(files)
        let last = files.filter { isGivenUp($0, given) }.union(documents.unsaved(in: files))
        // All at once, so that a page that hangs is waited for only once.
        let clean = files.subtracting(last).map { file in (file, Task { try await documents.close(file) }) }
        var hasChanged = false, failure: (any Error)?
        for (file, close) in clean {
            do {
                // It opens again there if the owner cancels after all.
                if let view = try await close.value { note(view, of: file) }
            } catch DocumentFailure.unsaved, DocumentFailure.notOpen {
                hasChanged = true
            } catch {
                failure = error
            }
        }
        if hasChanged { return .changed }
        if let failure, !leavingStuck { return .failed(failure) }
        guard await unanswered(files, given).isEmpty else { return .changed }
        let closes = last.map { file in Task { _ = try? await documents.close(file, unsaved: .discard) } }
        for close in closes { await close.value }
        return .closed
    }

    /// Whether something in this window is being closed or asked about.
    func isClosing(_ window: UUID) -> Bool { turns[window]?.isTaken ?? false }

    /// False if `work` said so, or if it never ran because the owner cancelled the one before.
    @discardableResult
    private func inTurn(_ window: UUID, _ work: () async -> Bool) async -> Bool {
        let turns = turns[window] ?? Turns()
        self.turns[window] = turns
        guard await turns.enter() else { return false }
        let isDone = await work()
        turns.leave(droppingOthers: !isDone)
        return isDone
    }

    // MARK: - Tabs from elsewhere

    /// Something was dropped on this window's tabs that isn't one of them.
    func receive(_ payload: TabPayload, at target: DropTarget, in window: UUID) {
        switch payload {
        case .file(nil, let file):
            if let place = session.locate(file), place.window != window { return go(to: file) }
            changeTabs(window) { $0.place([file], front: file, name: nil, at: target) }
        case .file(let source?, let file):
            guard session.openFiles(in: source).contains(file) else { return }
            transfer([file], front: file, name: nil, from: source, to: window, at: target)
        case .item(let source, let id):
            guard let item = state(source)?.workspaces.values.lazy.flatMap(\.strip.items).first(where: { $0.id == id })
            else { return }
            transfer(item.files, front: item.front, name: item.pileName, from: source, to: window, at: target)
        }
    }

    /// The tabs change at once. The documents follow with their text, saved or not, and until they have, the other page
    /// doesn't ask for them.
    private func transfer(
        _ files: [FileID], front: FileID, name: String?, from source: UUID, to window: UUID, at target: DropTarget
    ) {
        guard source != window, let old = state(source), let bridge = windows[window]?.bridge,
              inTransit.isDisjoint(with: files),
              // Its files are being closed this moment, and a tab from elsewhere would go with them.
              ending.isDisjoint(with: session.openFiles(in: window)) else { return }
        let views = files.compactMap { file in
            session.locate(file).flatMap { old.workspaces[$0.folder]?.views[file] }.map { (file, $0) }
        }
        var moved = session
        for folder in old.workspaces.keys {
            moved.changeStrip(source, folder: folder) { strip in files.forEach { strip.close(file: $0) } }
        }
        guard moved.changeStrip(window, { $0.place(files, front: front, name: name, at: target) }) else { return }
        for (file, view) in views { moved.setView(view, for: file, in: window) }

        moving.formUnion(files)
        session = moved
        refresh()
        if let target = windows[window] { target.panes.focus(target) }
        Task {
            // What fails here is tried once more when the file is shown, and said there.
            try? await documents.restore(into: bridge, Set(files))
            moving.subtract(files)
            refresh()
        }
    }

    // MARK: - Saving and quitting

    /// False if a file is not saved now. It is in front then, with the reason.
    @discardableResult
    func save(_ files: [FileID]) async -> Bool {
        for file in files {
            do { try await documents.save(file) } catch {
                explain(error, about: file)
                return false
            }
        }
        return true
    }

    func explain(_ error: any Error, about file: FileID? = nil) {
        if let file {
            go(to: file)
            switch error as? DocumentFailure {
            case .needsUTF8(let reason):
                if let window = session.locate(file)?.window { windows[window]?.offerUTF8(file, reason) }
                return
            // The bar says so.
            case .conflict: return
            default: break
            }
        }
        outside.tell(error.localizedDescription, file.flatMap(window) ?? windows[session.windows.first?.id ?? UUID()]?.window)
    }

    var hasOpenFiles: Bool { session.windows.contains { !session.openFiles(in: $0.id).isEmpty } }

    /// Whether the app may end now. Asks once, about all files in all windows, and always comes to an answer.
    func mayQuit() async -> Bool {
        guard !isQuitting else { return false }
        isQuitting = true
        var held: [UUID: Turns] = [:], given: GivenUp = [:]
        var mayQuit = false
        defer {
            // What the owner clicked behind the question goes with a Cancel, in every window.
            held.values.forEach { $0.leave(droppingOthers: !mayQuit) }
            isQuitting = false
            ending = []
            refresh()
        }
        while true {
            // A window that closes while it has our question would take the answer with it.
            while let window = windows.keys.filter({ held[$0] == nil }).min(by: { $0.uuidString < $1.uuidString }) {
                if isClosing(window), let asking = windows[window]?.window { outside.bringForward(asking) }
                let turns = turns[window] ?? Turns()
                self.turns[window] = turns
                // Cancel at its question means this, too.
                guard await turns.enter() else { return false }
                held[window] = turns
            }
            let all = { () -> Set<FileID>? in nil }
            guard await answered(&given, all, host: { [self] in
                let host = documents.unsaved().first.flatMap(window)
                if let host { outside.bringForward(host) }
                return host
            }) else { return false }
            guard windows.keys.allSatisfy({ held[$0] != nil }) else { continue }
            // Closing them removes their copies for recovery, or the next start would offer the text again. The clean ones
            // are closed, too, as the owner can type in them until then and cancel at the question about that.
            let files = windows.keys.reduce(into: Set(documents.unsaved())) { $0.formUnion(session.openFiles(in: $1)) }
            if case .closed = await close(files, given, leavingStuck: true), await unanswered(nil, given).isEmpty {
                mayQuit = true
                return true
            }
            ending = []
            refresh()
        }
    }

    // MARK: - The disk

    /// For whatever may have changed while another app was in front.
    func lookAtDisk() {
        windows.values.forEach {
            // Once a window: the other panes' trees are listed again when they are next shown.
            if $0.host === $0 { $0.sidebar.tree.refresh() }
            $0.retryMedia()
        }
        Task { await documents.diskChanged(below: FileID(URL(filePath: "/"))) }
        tex?.filesChanged(below: FileID(URL(filePath: "/")))
        windows.values.forEach { $0.readTeX(after: .milliseconds(300)) }
        tex?.lookForTeXLive()
    }
}

extension TabStrip {
    /// Puts files where they were dropped, as one tab. They come from elsewhere, or one may be open here already.
    mutating func place(_ files: [FileID], front: FileID, name: String?, at target: DropTarget) {
        if case .onto(let other) = target, items.contains(where: { $0.id == other }) {
            for file in files { pile(file: file, onto: other) }
        } else {
            guard let first = files.first else { return }
            open(first, permanent: true)
            if case .between(let before) = target { pull(file: first, before: before) }
            guard let home = active else { return }
            for file in files.dropFirst() { pile(file: file, onto: home) }
        }
        select(file: front)
        if let name, let home = active, items.first(where: { $0.id == home })?.pileName == nil { self.name(home, name) }
    }
}

/// Lets one after the other in, in the order they came.
@MainActor private final class Turns {
    private(set) var isTaken = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    /// False if the one before sent the others away.
    func enter() async -> Bool {
        guard isTaken else {
            isTaken = true
            return true
        }
        return await withCheckedContinuation { waiting.append($0) }
    }

    func leave(droppingOthers: Bool = false) {
        if droppingOthers {
            waiting.forEach { $0.resume(returning: false) }
            waiting = []
        }
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume(returning: true) }
    }
}
