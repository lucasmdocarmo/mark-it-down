import AppKit
import MarkITDownCore

/// One window, or one pane of a split one: the tabs, the sidebar and the page. It shows what the session says about it and
/// passes on what the owner does; it keeps nothing about folders and tabs itself.
@MainActor final class WindowController: NSWindowController, NSWindowDelegate {
    static let firstFrame = NSRect(x: 120, y: 120, width: 1100, height: 760)

    let id: UUID
    let bar: TabBarView
    /// The first pane's, for all of them.
    let sidebar: SidebarView
    /// This pane's own, which the sidebar shows while it is in use.
    let tree: FolderTreeView
    /// The folder in it.
    private var treeFolder: FileID?
    let content: WindowContent
    let panes: PaneView
    /// The first pane, for all others.
    private let first: WindowController?
    let container: SidebarContainer
    let page: PageView
    let web: EditorWebView
    let bridge: EditorBridge
    unowned let app: AppController
    private(set) lazy var requests = DocumentRequests(files: files, actions: documentActions())
    private let files: FileSchemeHandler
    let switcher = Switcher()
    /// The panel to open a file by name, while it is there, and what it looks through.
    var names: OpenByNamePanel?
    var search: (folder: FileID, names: NameSearch)?
    /// Whose headings the sidebar shows.
    var outlined: FileID?
    var headings: [Heading] = []
    /// Nil but for a TeX outline. See `OutlineView.cursorRow`.
    var outlineCursor: Int??
    /// What was read of the shown TeX file's project.
    var reading = TeXReading()
    /// Where in a file a link leads to, until the file is in the page.
    var goal: (file: FileID, fragment: String)?
    /// The line a jump wants, counted from 0, once the page has its file.
    var lineGoal: (file: FileID, line: Int)?
    /// Its Preview had to be ended.
    var slowPreview: FileID?
    private var watch: Task<Void, Never>?
    /// The compiling behind the PDF side, while there is one.
    var texJob: TeXJob?
    /// The TeX file, and the folder, whose project was asked for; and how often one was.
    var texAsked: (file: FileID, folder: FileID)?
    /// Where the PDFs of the last few projects were looked at here, by main file, the oldest first.
    var texPlaces: [(main: FileID, place: PDFSide.Place)] = []
    var texLookups = 0
    /// No project was found for it, so a save can change the answer.
    var texHasNone = false
    /// The view that ⌘/ goes back to.
    private var lastOtherView: ViewMode?
    /// Closed, so nothing of TeX is started any more.
    private var isEnded = false

    /// What was shown last, to tell what is new.
    private var shown: WindowState?
    /// The file whose text is in the page now.
    var fileInPage: FileID? { inPage.flatMap { bridge.isOpen($0) ? $0 : nil } }
    /// What the page was last told to show. Its document may be closed since.
    private var inPage: FileID?
    /// Chosen by the owner to be read or typed in. It gets the keyboard once it is in the page.
    var picked: FileID?
    private var isNaming = false
    private var opening: Set<FileID> = []
    /// Until the page answers, it may have the last file or the next one.
    private var isSwitching = 0
    /// Could not be shown. Tried again when something about it changes or the owner asks.
    private var failed: FileID?
    private var isRestoring = false
    /// Saving this file needs UTF-8, for this reason.
    private var needsUTF8: (file: FileID, reason: String)?

    /// A pane beside `first`, in its window, or else a window of its own.
    init(_ state: WindowState, app: AppController, beside first: WindowController? = nil) {
        id = state.id
        self.app = app
        self.first = first
        panes = first?.panes ?? PaneView()
        bar = TabBarView(windowID: state.id)
        let ownSidebar = SidebarView(folders: FolderList(current: state.current))
        sidebar = first?.sidebar ?? ownSidebar
        tree = ownSidebar.tree
        let places = PagePlaces()
        files = FileSchemeHandler { places.find($0) }
        web = EditorWebView(files: files, loadsWebMedia: app.session.preferences.webMedia)
        // In the same turn as the view, or the page's first message is missed.
        bridge = EditorBridge(webView: web, timeout: app.pageTimeout)
        page = PageView(web: web)
        container = SidebarContainer(sidebar: ownSidebar, content: page, sidebarWidth: state.shownSidebarWidth,
                                     hiddenByUser: first == nil ? state.sidebarHidden : true)
        content = WindowContent(bar: bar, container: container, isFirst: first == nil)
        super.init(window: first == nil ? AppWindow(contentRect: Self.firstFrame) : nil)

        content.sidebarButton.target = self
        content.sidebarButton.action = #selector(toggleSidebar)
        content.onFiles = { [unowned self] in open(dropped: $0) }
        web.onFiles = { [unowned self] in open(dropped: $0) }
        web.onCopy = { app.outside.copy($0) }
        web.pdfTarget = { [weak self] in self?.activeFile.map { self?.hasSide($0) == true } == true ? self : nil }
        content.onTab = { [unowned self] in apply(.receive($0, at: .between(before: nil))) }
        bar.moreItems = { [unowned self] in menuItems(for: $0) }
        if let window = super.window as? AppWindow { setUp(window, state) }
        panes.add(self)

        container.keyboardTarget = web
        container.onModeChange = { [unowned self] in show($0) }
        container.onSidebarChange = { [unowned self] _, _ in noteLayout() }
        show(container.mode)
        if first == nil { sidebar.delegate = self }
        bar.onAction = { [unowned self] in apply($0) }
        page.header.onMode = { [unowned self] in setMode($0) }
        page.header.onFolder = { [unowned self] in offerFolders() }
        bridge.onMessage = { [unowned self] in receive($0) }
        bridge.onEnd = { [unowned self] in restorePage() }
        places.find = { [weak self] id in
            guard let self, let file = bridge.file(withID: id) else { return nil }
            return (file.url, app.folder(of: file))
        }
        setUpFinding()
        page.share = app.session.texDivider
        page.onShare = { [unowned app] in app.noteDivider($0) }
        page.onTextWidth = { [unowned self] in setTextMargin() }
        watch = watchPage()
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    private func setUp(_ window: AppWindow, _ state: WindowState) {
        window.contentView = panes
        window.onMouseDown = { [weak self] event in
            guard let self else { return }
            panes.focus(at: event.locationInWindow)
            if panes.panes.contains(where: { $0.bar.bounds.contains($0.bar.convert(event.locationInWindow, from: nil)) }) {
                container.dismissOverlays()
            }
        }
        window.onKeyboard = { [weak self] in self?.panes.focus(holding: $0) }
        // A window can get events for a moment after it was closed.
        window.onEvent = { [weak self] in self?.panes.focused?.handle($0) ?? false }
        window.setFrame(state.frame.fitted(to: NSScreen.screens.map(\.visibleFrame)), display: false)
        window.delegate = self
    }

    /// The one it is a pane of.
    override var window: NSWindow? {
        get { first?.window ?? super.window }
        set { super.window = newValue }
    }

    var host: WindowController { first ?? self }
    var isFocused: Bool { panes.focused === self }

    /// Its documents are closed already.
    func end() {
        isEnded = true
        dropTeX()
        watch?.cancel()
        switcher.cancel()
        closeNames()
        bar.closeList()
        panes.remove(self)
        guard first == nil else { return }
        window?.delegate = nil
        window?.close()
    }

    // MARK: - Showing the session

    private var state: WindowState? { app.state(id) }
    private var workspace: Workspace? { state.flatMap { $0.workspaces[$0.current] } }
    var strip: TabStrip? { workspace?.strip }
    var currentFolder: FileID? { state?.current }
    var activeFile: FileID? { strip?.activeFile }

    /// After every change of the session or of a document.
    func show() {
        guard let state, let workspace else { return }
        let session = app.session, unsaved = Set(app.documents.unsaved())
        if shown?.current != state.current { closeNames() }
        bar.show(workspace.strip, changed: unsaved)
        // Only what is new, or this would undo a drag of the edge that is still going on.
        if shown?.shownSidebarWidth != state.shownSidebarWidth { container.sidebarWidth = state.shownSidebarWidth }

        if isFocused {
            sidebar.use(tree)
            sidebar.folders = FolderList(current: state.current, favorites: session.favorites, recents: session.recents,
                                         unsaved: folders(holding: unsaved), names: session.folderNames)
            if treeFolder != state.current {
                // First, as showing it can change the session and so come here again.
                treeFolder = state.current
                tree.show(state.current, options: session.preferences.listing, expanded: workspace.expanded)
            }
            tree.setOptions(session.preferences.listing)
            tree.activeFile = activeFile
            window?.title = activeFile?.url.lastPathComponent ?? name(of: state.current)
        }
        window?.isDocumentEdited = panes.panes.contains { !unsaved.isDisjoint(with: session.openFiles(in: $0.id)) }
        if shown.flatMap({ $0.workspaces[$0.current]?.strip.activeFile }) != activeFile {
            failed = nil
            page.header.wordCount = nil
            // Until those of the next file come, or the sidebar would jump.
            // Nor between two files of one TeX project, which have the same.
            if activeFile.map({ isMarkdown($0) || reading.index?.reaches($0) == true }) != true {
                showOutline([], of: nil)
            }
        }
        shown = state
        if !isEnded { showTeX() }
        showHeader()
        showFile()
    }

    private func folders(holding files: Set<FileID>) -> Set<FileID> {
        guard !files.isEmpty else { return [] }
        return Set(app.session.windows.flatMap(\.workspaces.values)
            .filter { !files.isDisjoint(with: $0.strip.items.flatMap(\.files)) }.map(\.folder))
    }

    func showHeader() {
        let header = page.header, folder = panes.panes.count > 1 ? currentFolder : nil
        header.folderName = folder.map(name(of:))
        header.folder.toolTip = folder?.path
        header.hasFile = activeFile != nil
        // A pane of a split names its folder also while it has no file.
        let isHidden = activeFile == nil && folder == nil, isNew = header.isHidden != isHidden
        header.isHidden = isHidden
        if isNew { page.needsLayout = true }
        guard let file = activeFile else { return page.ask(nil) { _ in } }
        let view = view(of: file), reason = app.documents.readOnlyReason(file)
        if page.side == nil {
            header.mode = view.mode
        } else {
            page.sideMode = view.mode
            header.mode = page.shownMode
        }
        moveKeyboard()
        header.setLock(view.readOnly || reason != nil, reason: reason)

        var question = ConflictBar.Question(app.documents.status(file))
        if question == nil, let needsUTF8, needsUTF8.file == file { question = .needsUTF8(needsUTF8.reason) }
        if question == nil, slowPreview == file { question = .slowPreview }
        page.finder.canReplace = view.mode != .preview && !view.readOnly && reason == nil
        // There is nothing to search beside a PDF that stands alone.
        if showsPDFAlone, page.showsFinder { page.finder.close() }
        page.ask(question) { [unowned self] in answer($0, about: file) }
    }

    /// As it was last looked at, or as the settings say for a file that is new here.
    private func view(of file: FileID) -> ViewState {
        if let view = workspace?.views[file] { return view }
        let preferences = app.session.preferences
        return ViewState(mode: isMarkdown(file) ? preferences.markdownOpensIn
            : hasSide(file) ? preferences.texOpensIn : preferences.otherOpensIn)
    }

    /// The page knows nothing of the PDF, which is not its to show: for a TeX file it has the contents.
    private func viewForPage(of file: FileID) -> ViewState {
        var view = view(of: file)
        if hasSide(file) { view.mode = .contents }
        return view
    }

    private func isMarkdown(_ file: FileID) -> Bool { TextKind.kind(ofName: file.url.lastPathComponent) == .markdown }

    func mode(of file: FileID) -> ViewMode { view(of: file).mode }
    func topLine(of file: FileID) -> Int { view(of: file).topLine }
    func cursor(of file: FileID) -> Int { view(of: file).head }

    /// Only notes it; the page is told by the caller.
    func show(_ mode: ViewMode, of file: FileID) {
        var view = view(of: file)
        view.mode = mode
        app.note(view, of: file)
    }

    private func show(_ mode: LayoutMode) {
        page.margin = mode.margin
        page.header.showsWordCount = mode.showsWordCount
        setTextMargin()
    }

    /// Beside a PDF the text has less room than the page.
    private func setTextMargin() {
        web.setMargin(page.textWidth.map(LayoutMode.margin(room:)) ?? container.mode.margin)
    }

    private func noteLayout() {
        guard first == nil, let window, !window.styleMask.contains(.fullScreen) else { return }
        app.note(frame: window.frame, sidebarHidden: container.hiddenByUser, sidebarWidth: container.sidebarWidth, of: id)
        // The container has this width already.
        if shown != nil { shown = state }
    }

    // MARK: - The page

    /// Brings the page in line with the active tab.
    private func showFile() {
        guard let file = activeFile else {
            if inPage != nil { emptyPage() }
            return page.say(panes.panes.count > 1 ? "Drag a tab here, or pick a file in the sidebar." : "Pick a file in the sidebar.")
        }
        guard file != fileInPage else {
            page.say(nil)
            goToGoal()
            goToLine()
            return giveKeyboard(to: file)
        }
        guard file != failed, !isRestoring, !bridge.hasEnded, !app.inTransit.contains(file), opening.insert(file).inserted else { return }
        Task {
            await bring(file)
            opening.remove(file)
            // Another tab may be in front by now, or this one again.
            app.fileArrived()
        }
    }

    /// Not if a text field or the folder menu has it by now.
    private func giveKeyboard(to file: FileID) {
        guard picked == file else { return }
        picked = nil
        if !(window?.firstResponder is NSText), !host.container.showsFolderMenu { window?.makeFirstResponder(keyboardView) }
    }

    private func bring(_ file: FileID) async {
        if await putInPage(file) { return }
        guard file == activeFile else { return }
        // Not the last file's text under this one's name, for it could be typed in.
        emptyPage()
        page.say(nil)
        let slow = Task {
            try await Task.sleep(for: .milliseconds(300))
            if file == activeFile, file != fileInPage, file != failed { page.say("Loading…") }
        }
        defer { slow.cancel() }
        await app.documents.open(file, in: bridge, view: viewForPage(of: file))
        guard file == activeFile, !app.inTransit.contains(file), !bridge.hasEnded else { return }
        if await putInPage(file) { return }
        // Its tab came here while it was being read. This waits for that; the text is in the other window's page then.
        await app.documents.fileChangedOnDisk(file)
        guard file == activeFile, !app.inTransit.contains(file), !bridge.hasEnded else { return }
        if case .unreadable = app.documents.status(file) {
            failed = file
            return page.say("")
        }
        var reason = DocumentFailure.page.localizedDescription
        do { try await app.documents.restore(into: bridge, [file]) } catch { reason = error.localizedDescription }
        if await putInPage(file) || file != activeFile { return }
        failed = file
        offerRetry(reason)
    }

    private func offerRetry(_ reason: String) {
        page.say(reason, button: "Try Again") { [unowned self] in
            failed = nil
            showFile()
        }
    }

    /// False if the page doesn't have the file.
    private func putInPage(_ file: FileID) async -> Bool {
        isSwitching += 1
        defer { isSwitching -= 1 }
        do { try await bridge.show(file) } catch { return false }
        // Answers come in the order of the calls, so this is what the page shows, active or not.
        if inPage != file {
            inPage = file
            page.finder.fileChanged()
            readTeX()
        }
        return true
    }

    private func emptyPage() {
        inPage = nil
        stopReadingTeX()
        showOutline([], of: nil)
        // Without a page there is no text in it either.
        Task { try? await bridge.show(nil) }
    }

    func documentChanged(_ file: FileID) {
        lookForProjectAgain(file)
        if failed == file { failed = nil }
        if needsUTF8?.file == file { needsUTF8 = nil }
    }

    /// The page crashed. The app still has all text.
    private func restorePage() {
        inPage = nil
        guard !isRestoring else { return }
        isRestoring = true
        Task {
            var failure: (any Error)?
            do { try await app.documents.restore(into: bridge, app.session.openFiles(in: id)) } catch { failure = error }
            isRestoring = false
            if let failure, bridge.hasEnded { offerRestart(failure) } else { showFile() }
        }
    }

    private func offerRestart(_ reason: any Error) {
        page.say(reason.localizedDescription, button: "Try Again") { [unowned self] in restorePage() }
    }

    private func receive(_ message: EditorMessage) {
        switch message {
        case .ready: setTextMargin()
        case .view(let file, let view):
            note(view, of: file)
            if outlineCursor != nil { markCursor(view.head, of: file) }
            else if file == outlined, isFocused { sidebar.outline.topLine = view.topLine }
        case .outline(let file, let headings):
            if file == activeFile { showOutline(headings, of: file, topLine: view(of: file).topLine) }
        case .found(let file, let report): if file == fileInPage { page.finder.show(report) }
        case .link(let file, let href): follow(href, from: file)
        case .askAccess(let file, let path): askAccess(path, from: file)
        case .formula(_, let latex): web.formula = latex
        case .stats(let file, let words): if file == activeFile { page.header.wordCount = words }
        case .edit(let file, _, _, _): app.noteEdit(of: file)
        }
    }

    func setMode(_ mode: ViewMode) {
        guard let file = activeFile else { return }
        let old = self.mode(of: file)
        guard old != mode else { return }
        if slowPreview == file { slowPreview = nil }
        if hasSide(file) { lastOtherView = mode == .contents ? old : mode }
        show(mode, of: file)
        let told = hasSide(file) ? .contents : mode
        Task {
            // Not open yet: then it opens in this mode.
            guard (try? await bridge.setMode(file, told)) != nil, let view = try? await bridge.view(file) else { return }
            app.documents.pageReported(view, of: file)
            note(view, of: file)
        }
    }

    /// The page says read-only of files that are only locked, too, and Contents of a TeX file in any of its views. The
    /// session keeps the owner's choices.
    private func note(_ view: ViewState, of file: FileID) {
        var view = view
        let kept = self.view(of: file)
        view.readOnly = kept.readOnly
        if hasSide(file) || kept.mode == .side { view.mode = kept.mode }
        app.note(view, of: file)
    }

    /// Whether what the owner does to the text now reaches the file whose tab is in front.
    var canType: Bool {
        guard let file = activeFile, file == fileInPage, isSwitching == 0, !showsPDFAlone else { return false }
        return app.documents.readOnlyReason(file) == nil && !view(of: file).readOnly
    }

    // MARK: - Trouble with a file

    func offerUTF8(_ file: FileID, _ reason: String) {
        needsUTF8 = (file, reason)
        showHeader()
    }

    private func answer(_ answer: ConflictBar.Answer, about file: FileID) {
        switch answer {
        case .keepMine: app.documents.keepMine(file)
        case .reload, .tryAgain: attempt(file) { try await $0.reload(file) }
        case .saveAsUTF8: attempt(file) { try await $0.saveAsUTF8(file) }
        case .showPreview: setMode(.preview)
        }
    }

    private func attempt(_ file: FileID, _ work: @escaping (DocumentController) async throws -> Void) {
        Task {
            do { try await work(app.documents) } catch { app.explain(error, about: file) }
            documentChanged(file)
            showHeader()
            showFile()
        }
    }

    // MARK: - The tabs

    private func apply(_ action: TabAction) {
        func change(_ edit: @escaping (inout TabStrip) -> Void) { app.changeTabs(id, edit) }
        switch action {
        case .select(let tab): change { $0.select(tab) }
        case .selectFile(let file): change { $0.select(file: file) }
        case .makePermanent(let file): change { $0.makePermanent(file) }
        case .close(let file): change { $0.close(file: file) }
        case .closePile(let tab): change { $0.close(item: tab) }
        case .closeOthers(let tab): change { $0.closeOthers(than: tab) }
        case .closeAll: change { $0.closeAll() }
        case .move(let tab, let before): change { $0.move(item: tab, before: before) }
        case .setPinned(let tab, let pinned): change { $0.setPinned(tab, pinned) }
        case .pile(let tab, let onto): change { $0.pile(item: tab, onto: onto) }
        case .pileFile(let file, let onto): change { $0.pile(file: file, onto: onto) }
        case .pileFolder(let file): change { $0.pileFolder(of: file) }
        case .pullOut(let file, let before): change { $0.pull(file: file, before: before) }
        case .unpile(let tab): change { $0.unpile(tab) }
        case .namePile(let tab, let name): change { $0.name(tab, name) }
        case .copyPath(let file): app.outside.copy(file.path)
        case .showInFinder(let file): app.outside.showInFinder(file.url)
        case .receive(let payload, let target): app.receive(payload, at: target, in: id)
        case .dropOnDesktop(let payload, let point): openWindow(for: payload, at: point)
        }
    }

    /// The same folder in a new window, whose tabs start under the pointer.
    private func openWindow(for payload: TabPayload, at point: NSPoint) {
        guard let state, let size = window?.frame.size else { return }
        let frame = NSRect(x: point.x - 140, y: point.y + TabBarView.height / 2 - size.height, width: size.width, height: size.height)
        app.receive(payload, at: .between(before: nil), in: app.newWindow(folder: state.current, frame: frame))
    }

    // MARK: - Files and folders

    /// Folders are switched to, text files opened. Asked elsewhere, as the disk may be slow.
    private func open(dropped urls: [URL]) {
        panes.focus(self)
        Task {
            let found = try? await offMain {
                let files = urls.map { FileID(($0 as NSURL).filePathURL ?? $0) }
                return (folder: files.first(where: FolderMenu.isFolder), texts: files.filter { TextKind.isText($0.url) })
            }
            guard let found else { return }
            if let folder = found.folder { app.openFolder(folder, in: id) }
            for file in found.texts { app.open(file, permanent: true, in: id) }
            if found.folder == nil, found.texts.isEmpty { NSSound.beep() }
        }
    }

    func openOutside(_ file: FileID) {
        Task {
            switch try? await offMain({ FileOpening.of(file) }) {
            case .inDefaultApp: app.outside.openInDefaultApp(file.url)
            case .showInFinder, nil: app.outside.showInFinder(file.url)
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        host.noteLayout()
        panes.panes.forEach { $0.placeNames() }
    }
    func windowDidMove(_ notification: Notification) { host.noteLayout() }
    func windowDidBecomeKey(_ notification: Notification) { app.use(id) }

    func windowWillEnterFullScreen(_ notification: Notification) { setTitleBar(isVisible: false) }
    func windowWillExitFullScreen(_ notification: Notification) { setTitleBar(isVisible: true) }

    /// In a full screen the title bar would lie over the tabs.
    private func setTitleBar(isVisible: Bool) {
        window?.toolbar?.isVisible = isVisible
        host.content.hasButtons = isVisible
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // It goes when its documents are closed. While a question is open there is one answer to wait for already.
        if sender.attachedSheet == nil { Task { await app.closeWindow(host.id) } }
        return false
    }
}

extension WindowController: SidebarDelegate {
    func sidebar(_ sidebar: SidebarView, open file: FileID, isText: Bool, permanent: Bool) {
        if isText { app.open(file, permanent: permanent, in: panes.focused?.id ?? id) } else { openOutside(file) }
    }

    func sidebar(_ sidebar: SidebarView, didSetExpanded folder: FileID, _ isExpanded: Bool) {
        let pane = panes.focused ?? self
        app.change { $0.setExpanded(folder, isExpanded, in: pane.id) }
    }

    func sidebar(_ sidebar: SidebarView, choose folder: FileID, inNewWindow: Bool) {
        if inNewWindow { app.newWindow(folder: folder) } else { app.openFolder(folder, in: panes.focused?.id ?? id) }
    }

    func sidebar(_ sidebar: SidebarView, setFavorite folder: FileID, _ isFavorite: Bool) {
        app.change { $0.setFavorite(folder.url, isFavorite) }
    }

    func sidebar(_ sidebar: SidebarView, forget folder: FileID) { app.change { $0.forget(folder) } }

    func sidebar(_ sidebar: SidebarView, rename folder: FileID) {
        guard window?.attachedSheet == nil else { return }
        Task {
            let now = name(of: folder)
            // Left as it is, the folder's own name would be kept as a given one.
            guard let typed = await app.outside.nameFolder(now, window), typed != now else { return }
            // The own name typed over a given one is not stored either, so that the name goes on following the folder.
            let isOwn = typed.trimmingCharacters(in: .whitespacesAndNewlines) == folder.url.lastPathComponent
            app.change { $0.setFolderName(folder, isOwn ? nil : typed) }
        }
    }

    func sidebar(_ sidebar: SidebarView, locate folder: FileID) {
        let pane = (panes.focused ?? self).id
        app.outside.chooseFolder(window) { [weak self] url in self?.app.replaceSavedFolder(folder, with: url, in: pane) }
    }

    func sidebar(_ sidebar: SidebarView, newFileIn folder: FileID?) { (panes.focused ?? self).makeFile(in: folder) }

    func sidebarOpenFolder(_ sidebar: SidebarView, inNewWindow: Bool) {
        (panes.focused ?? self).chooseFolder(inNewWindow: inNewWindow)
    }

    private func chooseFolder(inNewWindow: Bool) {
        app.outside.chooseFolder(window) { [weak self] url in
            guard let self else { return }
            app.openFolder(url, in: id, inNewWindow: inNewWindow)
        }
    }
}

// MARK: - Commands of the menu bar

extension WindowController: NSMenuItemValidation {
    @objc func openFolder(_ sender: Any?) { chooseFolder(inNewWindow: false) }
    @objc func openFolderInNewWindow(_ sender: Any?) { chooseFolder(inNewWindow: true) }

    /// Beside the file in front, or else in the open folder.
    @objc func newFile(_ sender: Any?) {
        let beside = activeFile.map { FileID($0.url.deletingLastPathComponent()) }
        makeFile(in: beside.flatMap { beside in currentFolder.flatMap { beside.path.hasPrefix($0.path + "/") ? beside : nil } })
    }

    /// Asks for a name until one works or the owner gives up.
    private func makeFile(in folder: FileID?) {
        guard !isNaming, window?.attachedSheet == nil, let folder = folder ?? currentFolder else { return }
        isNaming = true
        Task {
            defer { isNaming = false }
            var name = "Untitled.md", problem: String?
            while let typed = await app.outside.nameFile(folder.url, name, problem, window) {
                name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                do {
                    let url = try FileOperations.newFile(in: folder.url, named: name)
                    guard app.windows[id] === self else { return }
                    tree.refresh(folder)
                    // Such as an empty picture: nothing here could show it.
                    guard TextKind.isText(url) else { return }
                    let file = FileID(url)
                    picked = file
                    app.open(file, permanent: true, in: id)
                    // Preview has nothing to show yet and takes no typing.
                    if activeFile == file { setMode(.contents) }
                    return
                } catch { problem = error.localizedDescription }
            }
        }
    }

    @objc func newFromTemplate(_ sender: NSMenuItem) {
        if let template = sender.representedObject as? String { app.newFromTemplate(template, in: id) }
    }

    @objc func saveFolder(_ sender: Any?) {
        guard let folder = currentFolder else { return }
        let isSaved = app.session.favorites.contains(folder)
        app.change { $0.setFavorite(folder.url, !isSaved) }
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? FileID { app.openFolder(folder.url, in: id) }
    }

    @objc func saveDocument(_ sender: Any?) {
        guard let file = activeFile else { return }
        Task { await app.save([file]) }
    }

    /// The tab, or the pane or window once it has none.
    @objc func closeTab(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        guard let file = activeFile else {
            guard panes.panes.count > 1 else { window?.performClose(sender); return }
            // The first one has the sidebar, so the one beside it goes for it, and its folder and tabs come over.
            let pane = first == nil ? panes.panes[1] : self
            Task { await app.join(pane.id) }
            return
        }
        apply(.close(file))
    }

    @objc func showContents(_ sender: Any?) { setMode(.contents) }
    @objc func showPreview(_ sender: Any?) { setMode(.preview) }
    @objc func showSide(_ sender: Any?) { if page.side != nil, page.isWide { setMode(.side) } }

    @objc func toggleMode(_ sender: Any?) {
        guard let file = activeFile else { return }
        guard hasSide(file) else { return setMode(view(of: file).mode == .contents ? .preview : .contents) }
        guard page.shownMode == .contents else { return setMode(.contents) }
        let other = lastOtherView ?? .side
        setMode(other == .side && !page.isWide ? .preview : other)
    }

    @objc func toggleReadOnly(_ sender: Any?) {
        guard let file = activeFile else { return }
        let isOn = !view(of: file).readOnly
        Task {
            do {
                try await app.documents.setReadOnly(file, isOn)
                // The rest of it may have changed in the meantime.
                var view = view(of: file)
                view.readOnly = isOn
                app.note(view, of: file)
            } catch { app.explain(error, about: file) }
        }
    }

    @objc func toggleSidebar(_ sender: Any?) { host.container.toggleSidebar() }
    @objc func toggleAllFiles(_ sender: Any?) { app.change { $0.preferences.listing.allFiles.toggle() } }
    @objc func toggleHiddenFiles(_ sender: Any?) { app.change { $0.preferences.listing.hidden.toggle() } }
    @objc func switchFolder(_ sender: Any?) { host.container.toggleFolderMenu() }
    @objc func showPreviousFolder(_ sender: Any?) { app.change { $0.flipBack(id) } }
    @objc func showNextTab(_ sender: Any?) { selectTab(1) }
    @objc func showPreviousTab(_ sender: Any?) { selectTab(-1) }
    @objc func showPile(_ sender: Any?) { bar.openPileList() }

    private func selectTab(_ step: Int) {
        guard let strip = workspace?.strip, let now = strip.items.firstIndex(where: { $0.id == strip.active }) else { return }
        apply(.select(strip.items[(now + step + strip.items.count) % strip.items.count].id))
    }

    /// The LaTeX menu is for TeX files only, and most of it for one whose project is there.
    private func validateTeX(_ item: NSMenuItem, for file: FileID?) -> Bool {
        let isTeX = file.map(hasSide) ?? false, job = isTeX ? texJob : nil
        let value = item.representedObject as? String
        func check(_ isOn: Bool) { item.state = isOn ? .on : .off }
        switch item.action {
        case #selector(chooseMainFile): return isTeX
        case #selector(chooseTeXOpensIn):
            check(value == app.session.preferences.texOpensIn.rawValue)
            return isTeX
        case #selector(chooseEngine):
            check(job != nil && value == job?.settings.engine?.rawValue ?? "")
            if let engine = value.flatMap(TeXEngine.init), engine != .tectonic {
                item.title = app.tex?.hasTeXLive == false ? "\(engine.title) (TeX Live isn’t installed)" : engine.title
            }
        // The answer can be taken back from any file.
        case #selector(toggleTectonicDownloads):
            check(app.session.preferences.tectonicMayDownload == true)
            return true
        case #selector(chooseTrigger): check(value == job?.settings.trigger.rawValue)
        case #selector(stopTeX): return job.map { $0.phase != .idle } ?? false
        case #selector(showInPDF): return job?.shown != nil && file == fileInPage
        case #selector(exportPDF): return job?.shown?.pdf != nil
        default: break
        }
        return job != nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let state, let strip = workspace?.strip else { return false }
        let file = strip.activeFile, listing = app.session.preferences.listing
        func check(_ isOn: Bool) { item.state = isOn ? .on : .off }
        switch item.action {
        case #selector(saveDocument): return file.map { !app.documents.unsaved(in: [$0]).isEmpty } ?? false
        case #selector(closeTab): item.title = file != nil ? "Close Tab" : panes.panes.count > 1 ? "Close Pane" : "Close Window"
        case #selector(showContents), #selector(showPreview), #selector(showSide):
            let isTeX = file.map(hasSide) ?? false
            if item.action == #selector(showPreview) { item.title = isTeX ? "PDF" : "Preview" }
            let wanted: ViewMode = item.action == #selector(showContents) ? .contents
                : item.action == #selector(showSide) ? .side : .preview
            check(file.map { isTeX ? page.shownMode : view(of: $0).mode } == wanted)
            return item.action == #selector(showSide) ? isTeX && page.isWide : file != nil
        case #selector(toggleMode): return file != nil
        case #selector(compileTeX), #selector(stopTeX), #selector(showInPDF), #selector(chooseEngine), #selector(chooseTrigger),
             #selector(chooseMainFile), #selector(chooseTeXOpensIn), #selector(exportPDF),
             #selector(toggleTectonicDownloads):
            return validateTeX(item, for: file)
        case #selector(findText), #selector(findNextMatch), #selector(findPreviousMatch), #selector(findSelection):
            return fileInPage != nil
        case #selector(toggleReadOnly):
            guard let file else { check(false); return false }
            let isLocked = app.documents.readOnlyReason(file) != nil
            check(isLocked || view(of: file).readOnly)
            return !isLocked && fileInPage == file
        case #selector(saveFolder):
            item.title = app.session.favorites.contains(state.current) ? "Remove from Saved Folders" : "Save Folder"
        case #selector(toggleSidebar): item.title = host.container.mode.sidebar == .hidden ? "Show Sidebar" : "Hide Sidebar"
        case #selector(splitWindow):
            check(item.tag == panes.panes.count)
            return item.tag != panes.panes.count
        case #selector(toggleAllFiles): check(listing.allFiles)
        case #selector(toggleHiddenFiles): check(listing.hidden)
        case #selector(showPreviousFolder): return !state.history.isEmpty
        case #selector(showNextTab), #selector(showPreviousTab): return strip.items.count > 1
        case #selector(showPile): return strip.items.contains { $0.id == strip.active && $0.isPile }
        default: break
        }
        return true
    }
}
