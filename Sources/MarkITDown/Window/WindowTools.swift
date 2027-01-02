import AppKit
import MarkITDownCore
import WebKit

/// Tells the page's loader which file a request belongs to. The loader is made before the window that knows.
@MainActor final class PagePlaces {
    var find: (String) -> FileSchemeHandler.Place? = { _ in nil }
}

// MARK: - What a document asks for

extension WindowController {
    func documentActions() -> DocumentRequests.Actions {
        DocumentRequests.Actions(
            openOutside: { [unowned self] in app.outside.openLink($0) },
            openTab: { [unowned self] url, fragment in
                let file = FileID(url)
                app.open(file, permanent: true, in: id)
                if let fragment { app.controller(of: file)?.go(to: fragment, in: file) }
            },
            openInItsProgram: { [unowned self] in openOutside(FileID($0)) },
            showInFinder: { [unowned self] in app.outside.showInFinder($0) },
            ask: { [unowned self] in await app.outside.allow($0, window) },
            reportMissing: { [unowned self] in app.outside.tell("“\($0.onOneLine)” can’t be found.", window) })
    }

    func follow(_ href: String, from file: FileID) {
        Task { await requests.follow(href, document: file.url, folder: app.folder(of: file)) }
    }

    func askAccess(_ path: String, from file: FileID) {
        Task {
            if await requests.askAccess(path, document: file.url, folder: app.folder(of: file)) { retryMedia() }
        }
    }

    /// Pictures that were missing may be there by now, or allowed.
    func retryMedia() {
        guard fileInPage != nil else { return }
        Task { try? await bridge.command("retryMedia") }
    }

    /// To a heading or named place, once the file is in the page.
    func go(to fragment: String, in file: FileID) {
        goal = (file, fragment)
        goToGoal()
    }

    func goToGoal() {
        guard let goal, goal.file == fileInPage else { return }
        self.goal = nil
        Task { try? await bridge.command("goTo", goal.fragment) }
    }
}

// MARK: - Finding

extension WindowController {
    func setUpFinding() {
        let finder = page.finder
        finder.send = { [unowned self] request in
            guard let file = fileInPage else { return }
            Task { try? await bridge.find(file, request) }
        }
        finder.onClose = { [unowned self] in
            page.showsFinder = false
            window?.makeFirstResponder(keyboardView)
        }
        switcher.host = content
        switcher.files = { [unowned self] in recentFiles() }
        switcher.onOpen = { [unowned self] file in
            picked = file
            app.changeTabs(id) { $0.select(file: file) }
        }
        // It is the same one in all panes.
        guard host === self else { return }
        let outline = sidebar.outline
        outline.onChoose = { [unowned self] line in
            guard let pane = panes.focused, let file = pane.fileInPage else { return }
            if pane.choseSection(sidebar.outline.chosenRow) { return }
            guard file == pane.outlined else { return }
            sidebar.onPick?(true)
            Task { try? await pane.bridge.reveal(file, line: line) }
        }
        outline.onEscape = { [unowned self] in
            container.dismissOverlays()
            window?.makeFirstResponder(panes.focused?.keyboardView)
        }
    }

    private func recentFiles() -> [ListedFile] {
        guard let strip else { return [] }
        let changed = Set(app.documents.unsaved())
        return strip.recent.map { file in
            let label = strip.label(for: file)
            let folder = label.folder ?? file.url.deletingLastPathComponent().lastPathComponent
            return ListedFile(file: file, name: label.name.onOneLine, folder: folder.onOneLine,
                              isChanged: changed.contains(file), isFront: file == strip.activeFile)
        }
    }

    /// Nil for a file that has none, or whose page has not told yet.
    func showOutline(_ headings: [Heading], of file: FileID?, topLine: Int = 0, cursorRow: Int?? = nil) {
        outlined = file
        self.headings = headings
        outlineCursor = cursorRow
        guard panes.focused === self else { return }
        sidebar.outline.cursorRow = cursorRow
        guard cursorRow != nil else {
            sidebar.outline.topLine = topLine
            sidebar.outline.headings = headings
            return
        }
        // The rows first: the mark is about the new ones.
        sidebar.outline.headings = headings
        sidebar.outline.markCursor()
    }

    /// After another pane had its own there.
    func showOwnOutline() {
        showOutline(headings, of: outlined, topLine: outlined.flatMap { strip?.activeFile == $0 ? topLine(of: $0) : nil } ?? 0,
                    cursorRow: outlineCursor)
    }

    @objc func findText(_ sender: Any?) {
        guard fileInPage != nil else { return }
        showText()
        page.showsFinder = true
        page.finder.start()
    }

    @objc func findNextMatch(_ sender: Any?) { page.showsFinder ? page.finder.findNext() : findText(sender) }
    @objc func findPreviousMatch(_ sender: Any?) { page.showsFinder ? page.finder.findPrevious() : findText(sender) }

    @objc func findSelection(_ sender: Any?) {
        guard let file = fileInPage else { return }
        showText()
        Task {
            guard let text = try? await bridge.selectedText(file), file == fileInPage else { return }
            page.showsFinder = page.showsFinder || !text.isEmpty
            page.finder.find(selection: text)
        }
    }

    @objc func openByName(_ sender: Any?) {
        guard names == nil else { return closeNames() }
        guard let folder = currentFolder else { return }
        if search?.folder != folder { search = (folder, NameSearch(root: folder.url)) }
        let panel = OpenByNamePanel(folder: folder.url, search: search!.names)
        panel.onOpen = { [unowned self] file, inNewWindow in
            closeNames()
            let isNew = inNewWindow && app.controller(of: file) == nil
            app.open(file, permanent: true, in: isNew ? app.newWindow(folder: folder) : id)
        }
        panel.onClose = { [unowned self, weak panel] in
            guard let panel, names === panel else { return }
            names = nil
            let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: panel) ?? false
            panel.removeFromSuperview()
            if hadKeyboard { window?.makeFirstResponder(keyboardView) }
        }
        panel.onResize = { [unowned self] in placeNames() }
        names = panel
        content.addSubview(panel)
        placeNames()
        panel.start()
    }

    func closeNames() { names?.close() }

    func placeNames() {
        guard let names, let room = names.superview?.bounds else { return }
        let top = TabBarView.height
        names.frame = NSRect(panel: names.fittingSize, in: NSRect(x: 0, y: top, width: room.width, height: max(room.height - top, 0)))
    }

    /// True for a press or a key that ends here.
    func handle(_ event: NSEvent) -> Bool {
        if switcher.handle(event) { return true }
        if let names, [.leftMouseDown, .rightMouseDown].contains(event.type),
           !names.bounds.contains(names.convert(event.locationInWindow, from: nil)) { closeNames() }
        return false
    }
}

// MARK: - A page that hangs

extension WindowController {
    /// A document can hold up its page for ever. Such a page is ended, and comes back with all text.
    func watchPage() -> Task<Void, Never> {
        Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(2), clock: .suspending)) != nil {
                await self?.lookAtPage()
            }
        }
    }

    /// Only while the owner looks at it: macOS slows down a page that nobody sees.
    private var isWatched: Bool { NSApp.isActive && window?.occlusionState.contains(.visible) == true }

    private func lookAtPage() async {
        guard isWatched, let file = fileInPage else { return }
        do { _ = try await bridge.view(file) } catch EditorBridge.Failure.noAnswer {
            if isWatched, file == fileInPage { endPage() }
        } catch {}
    }

    /// The file comes back as plain text, or it would hang again at once.
    func endPage() {
        if let file = fileInPage, mode(of: file) == .preview, !hasSide(file) {
            slowPreview = file
            app.documents.pageMode(.contents, of: file)
            show(.contents, of: file)
        }
        web.endProcess()
    }
}

// MARK: - TeX

extension WindowController {
    /// Whether this file has the three views: a TeX source, or a part of the project whose PDF is there.
    func hasSide(_ file: FileID) -> Bool {
        let name = file.url.lastPathComponent
        return TextKind.isTeX(name) || TextKind.isTeXPart(name) && texJob?.project.contains(file) == true
    }

    var showsPDFAlone: Bool { page.side != nil && page.shownMode == .preview }

    /// What typing and the commands go to. Not the page while it is hidden behind the PDF.
    var keyboardView: NSView {
        guard let side = page.side, showsPDFAlone, page.message.isHidden else { return web }
        return side.keyboardView
    }

    /// Takes the keyboard from a view that went out of sight with a change of view.
    func moveKeyboard() {
        if panes.focused === self { host.container.keyboardTarget = keyboardView }
        guard let view = window?.firstResponder as? NSView else { return }
        let isLost = view.isDescendant(of: web) && showsPDFAlone && page.message.isHidden
            || page.side.map { view.isDescendant(of: $0) && $0.isHidden } == true
        if isLost { window?.makeFirstResponder(keyboardView) }
    }

    /// Find is in the text: from the PDF alone it goes there first.
    private func showText() {
        if showsPDFAlone { setMode(page.isWide ? .side : .contents) }
    }

    /// Brings the PDF side in line with the active tab. The PDF is the project's: another of its files keeps it.
    func showTeX() {
        guard let file = activeFile, let folder = currentFolder, hasSide(file) else { return dropTeX() }
        if page.side == nil { page.side = makeSide() }
        guard texAsked?.file != file || texAsked?.folder != folder else { return }
        texAsked = (file, folder)
        // An answer still on its way is about another file.
        texLookups += 1
        guard TextKind.isTeX(file.url.lastPathComponent) else { return }
        if texJob?.project.contains(file) != true {
            releaseTeX()
            page.side?.show(nil)
        }
        // A large folder takes a while to look through.
        if texJob == nil, app.texDesk() != nil { page.side?.say("Looking for the main file…") }
        findProject(of: file, in: folder)
    }

    private func findProject(of file: FileID, in folder: FileID) {
        // Without a desk nothing is ever compiled.
        guard let desk = app.texDesk() else { return }
        texHasNone = false
        texLookups += 1
        let lookup = texLookups
        Task { [weak self] in
            let found = await desk.project(of: file, in: folder.url)
            guard let self, lookup == texLookups, file == activeFile else { return }
            show(found, of: file, in: desk)
        }
    }

    private func show(_ found: TeXMain, of file: FileID, in desk: TeXDesk) {
        if case .found(let main) = found {
            if let job = texJob, job.project.main != main { keepPlace() }
            let old = texJob
            texJob = desk.use(main, by: self)
            if texJob !== old { page.side?.restore = texPlaces.first { $0.main == main }?.place }
        } else if texJob?.project.contains(file) != true || found != .none {
            // A new chapter that nothing includes yet keeps the project's PDF.
            releaseTeX()
        }
        // With the project known, its sections and words are those of all its files.
        readTeX()
        guard let side = page.side else { return }
        side.show(texJob)
        showProblems()
        guard texJob == nil else { return }
        texHasNone = true
        switch found {
        case .found: break
        case .none:
            side.say("This file is not a whole document, and no main file includes it.")
        case .several(let mains):
            let folder = currentFolder.map { $0.path + "/" } ?? ""
            side.say("More than one document includes this file. Which one should be shown?", buttons: mains.map { main in
                let name = main.path.hasPrefix(folder) ? String(main.path.dropFirst(folder.count)) : main.path
                return (name.onOneLine, { [weak self] in self?.choose(main, for: file) })
            })
        case .above(let main):
            side.say("This file names “\(main.url.lastPathComponent.onOneLine)” as its main file, which is above this folder.",
                     buttons: [("Include the Folder Above", { [weak self] in self?.choose(main, for: file) })])
        }
    }

    private func choose(_ main: FileID, for file: FileID) {
        app.change { $0.texMains[file] = main }
    }

    /// After a save: the file may have a project now, or name another main file at its top.
    func lookForProjectAgain(_ file: FileID) {
        guard file == activeFile, app.documents.status(file) != .changed,
              let asked = texAsked, asked.file == file else { return }
        if texHasNone { return findProject(of: file, in: asked.folder) }
        guard TextKind.isTeX(file.url.lastPathComponent) else { return }
        Task {
            // Off the main thread, as the disk may be slow. `% !TeX root` is near the top.
            let head = try? await offMain {
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                return String(decoding: try handle.read(upToCount: 4096) ?? Data(), as: UTF8.self)
            }
            guard head?.localizedCaseInsensitiveContains("!TeX root") == true, file == activeFile else { return }
            findProject(of: file, in: asked.folder)
        }
    }

    func texChanged(_ job: TeXJob) {
        guard job === texJob else { return }
        page.side?.show(job)
        showProblems()
    }

    /// A failure is said in the bar only while an older PDF is there; without one the PDF side says it.
    private func showProblems() {
        let job = texJob
        let trouble = job.flatMap { job in job.shown == nil ? nil : page.side?.trouble(job.last?.failure, of: job) }
        page.problems.show(job, trouble: trouble)
    }

    private func keepPlace() {
        guard let main = texJob?.project.main, let place = page.side?.place else { return }
        texPlaces.removeAll { $0.main == main }
        texPlaces.append((main, place))
        if texPlaces.count > TeXDesk.mostKept { texPlaces.removeFirst() }
    }

    private func releaseTeX() {
        guard texJob != nil else { return }
        keepPlace()
        texJob = nil
        app.tex?.letGo(self)
        showProblems()
    }

    /// The pane shows no TeX project any more.
    func dropTeX() {
        texAsked = nil
        texHasNone = false
        texLookups += 1
        releaseTeX()
        guard let side = page.side else { return }
        if let view = window?.firstResponder as? NSView, view.isDescendant(of: side) { window?.makeFirstResponder(web) }
        page.side = nil
    }

    private func makeSide() -> PDFSide {
        let side = PDFSide()
        side.openLink = { [weak self] in self?.app.outside.openLink($0) }
        side.compileAnyway = { [weak self] main in
            self?.app.change { $0.texProjects[main, default: TeXSettings()].allowsManyFiles = true }
        }
        side.allowDownloads = { [weak self] in self?.allowDownloads($0) }
        page.share = app.session.texDivider
        side.onPoint = { [weak self] in self?.jump(page: $0, at: $1) }
        let problems = page.problems
        problems.onJump = { [weak self] in self?.jump(to: $0) }
        problems.onLog = { [weak self] in self?.app.outside.openInDefaultApp($0) }
        problems.onStop = { [weak self] in self?.texJob?.stop() }
        problems.onCopy = { [weak self] in self?.app.outside.copy($0) }
        problems.include = { [weak self] in self?.widening(for: $0) }
        problems.tryTectonic = { [weak self] in
            guard self?.app.tex?.hasTectonic == true else { return nil }
            return { [weak self] in self?.changeProject { $0.engine = .tectonic } }
        }
        return side
    }
}

// MARK: - TeX: jumps and commands

extension WindowController {
    /// Shows where the cursor's line is in the PDF. With typing since that PDF, it is the best line known.
    @objc func showInPDF(_ sender: Any?) {
        guard let file = activeFile, file == fileInPage, let job = texJob, let side = page.side else { return NSSound.beep() }
        Task {
            guard let view = try? await bridge.view(file), let text = try? await bridge.text(file),
                  let path = await job.texPath(of: file), let sync = await side.syncTeX() else { return NSSound.beep() }
            // The page counts lines from 0, TeX from 1.
            let places = sync.places(path: path, line: SyncTeX.line(at: view.head, in: text) + 1)
            guard file == activeFile, job === texJob, !places.isEmpty else { return NSSound.beep() }
            if page.shownMode == .contents { setMode(page.isWide ? .side : .preview) }
            page.layoutSubtreeIfNeeded()
            if !side.mark(places) { NSSound.beep() }
        }
    }

    private func jump(page number: Int, at point: CGPoint) {
        guard let job = texJob, let side = page.side else { return }
        Task {
            guard let found = await side.syncTeX()?.source(page: number, at: point),
                  let file = await job.original(of: found.path), job === texJob else { return NSSound.beep() }
            goTo(file, line: found.line - 1)
        }
    }

    /// To where TeX said a problem is. It may be in a file of TeX Live's, which is not the owner's to change.
    private func jump(to problem: TeXProblem) {
        guard let job = texJob, let path = problem.path else { return NSSound.beep() }
        Task {
            guard let file = await job.original(of: path), job === texJob else { return NSSound.beep() }
            goTo(file, line: (problem.line ?? 1) - 1)
        }
    }

    /// Opens the file if needed, here or where its tab is, and puts the cursor in the line, counted from 0.
    func goTo(_ file: FileID, line: Int) {
        let target = app.session.locate(file).flatMap { app.windows[$0.window] } ?? self
        target.lineGoal = (file, max(line, 0))
        app.open(file, permanent: false, in: id)
        target.goToLine()
    }

    /// Once the page has the file the line is wanted in.
    func goToLine() {
        guard let goal = lineGoal, goal.file == fileInPage, goal.file == activeFile else { return }
        lineGoal = nil
        if showsPDFAlone { setMode(page.isWide ? .side : .contents) }
        window?.makeFirstResponder(web)
        Task { try? await bridge.reveal(goal.file, line: goal.line) }
    }

    /// Include the Folder Above, for a file outside the project. Nil where that can't help: home, Desktop, Documents and
    /// Downloads are never a whole project.
    private func widening(for problem: TeXProblem) -> (() -> Void)? {
        guard let job = texJob, let desk = app.tex, problem.foldersUp > 0 else { return nil }
        var settings = job.settings
        settings.levelsAbove = max(problem.foldersUp, settings.levelsAbove + 1)
        let main = job.project.main, levels = settings.levelsAbove
        guard TeXProject(main: main, settings: settings, home: desk.home).root != job.project.root else { return nil }
        return { [weak self] in
            self?.app.change { $0.texProjects[main, default: TeXSettings()].levelsAbove = levels }
        }
    }

    @objc func compileTeX(_ sender: Any?) { texJob?.compile() }
    @objc func stopTeX(_ sender: Any?) { texJob?.stop() }

    @objc func chooseEngine(_ sender: NSMenuItem) {
        let engine = (sender.representedObject as? String).flatMap(TeXEngine.init)
        changeProject { $0.engine = engine }
    }

    @objc func chooseTrigger(_ sender: NSMenuItem) {
        guard let trigger = (sender.representedObject as? String).flatMap(TeXTrigger.init) else { return }
        changeProject { $0.trigger = trigger }
    }

    @objc func toggleTectonicDownloads(_ sender: Any?) {
        allowDownloads(app.session.preferences.tectonicMayDownload != true)
    }

    /// One answer for the whole app.
    private func allowDownloads(_ isAllowed: Bool) {
        app.change { $0.preferences.tectonicMayDownload = isAllowed }
    }

    private func changeProject(_ edit: (inout TeXSettings) -> Void) {
        guard let main = texJob?.project.main else { return }
        app.change { edit(&$0.texProjects[main, default: TeXSettings()]) }
    }

    @objc func chooseTeXOpensIn(_ sender: NSMenuItem) {
        guard let mode = (sender.representedObject as? String).flatMap(ViewMode.init) else { return }
        app.change { $0.preferences.texOpensIn = mode }
    }

    @objc func chooseMainFile(_ sender: Any?) {
        guard let file = activeFile else { return }
        let start = texJob?.project.root ?? file.url.deletingLastPathComponent()
        Task {
            guard let url = await app.outside.chooseMain(start, window) else { return }
            guard TextKind.isTeX(url.lastPathComponent) else { return NSSound.beep() }
            let main = FileID(url), old = texJob?.project.main
            app.change { session in
                // The other files that led to the old one lead to the new one.
                if let old {
                    for (asked, chosen) in session.texMains where chosen == old { session.texMains[asked] = main }
                    session.texMains[old] = main
                }
                session.texMains[file] = main
            }
        }
    }

    /// A copy of the PDF that is shown, where the owner says. The app puts it nowhere by itself.
    @objc func exportPDF(_ sender: Any?) {
        guard let job = texJob, let url = job.shown?.pdf else { return }
        let name = job.project.main.url.deletingPathExtension().lastPathComponent + ".pdf"
        // Said before it is saved, as a copy doesn't carry the mark.
        let note: String? = if job.isOld {
            "This PDF is an old one, from before the last compile, which had errors."
        } else if job.shown?.isUnfinished == true {
            "This PDF is unfinished: TeX had errors."
        } else if job.isStale {
            "This PDF is behind the text."
        } else {
            nil
        }
        Task {
            do {
                // Read first: a compile that ends while the panel is open takes the file away.
                let data = try await offMain { try Data(contentsOf: url) }
                guard let place = await app.outside.savePDF(name, note, window) else { return }
                // All of it or nothing, and a link there is replaced, not followed.
                try await offMain { try data.write(to: place, options: .atomic) }
            } catch {
                app.outside.tell("The PDF couldn’t be saved: \(error.localizedDescription)", window)
            }
        }
    }
}
