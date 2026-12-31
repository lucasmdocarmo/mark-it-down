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
            window?.makeFirstResponder(web)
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
            guard let pane = panes.focused, let file = pane.fileInPage, file == pane.outlined else { return }
            sidebar.onPick?(true)
            Task { try? await pane.bridge.reveal(file, line: line) }
        }
        outline.onEscape = { [unowned self] in
            container.dismissOverlays()
            window?.makeFirstResponder(panes.focused?.web)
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
    func showOutline(_ headings: [Heading], of file: FileID?, topLine: Int = 0) {
        outlined = file
        self.headings = headings
        guard panes.focused === self else { return }
        sidebar.outline.topLine = topLine
        sidebar.outline.headings = headings
    }

    /// After another pane had its own there.
    func showOwnOutline() {
        showOutline(headings, of: outlined, topLine: outlined.flatMap { strip?.activeFile == $0 ? topLine(of: $0) : nil } ?? 0)
    }

    @objc func findText(_ sender: Any?) {
        guard fileInPage != nil else { return }
        page.showsFinder = true
        page.finder.start()
    }

    @objc func findNextMatch(_ sender: Any?) { page.showsFinder ? page.finder.findNext() : findText(sender) }
    @objc func findPreviousMatch(_ sender: Any?) { page.showsFinder ? page.finder.findPrevious() : findText(sender) }

    @objc func findSelection(_ sender: Any?) {
        guard let file = fileInPage else { return }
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
            if hadKeyboard { window?.makeFirstResponder(web) }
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
        if let file = fileInPage, mode(of: file) == .preview {
            slowPreview = file
            app.documents.pageMode(.contents, of: file)
            show(.contents, of: file)
        }
        web.endProcess()
    }
}
