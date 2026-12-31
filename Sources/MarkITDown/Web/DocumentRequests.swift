import Foundation

/// Carries out what the page passes on from a document after a click: following a link, showing a file from elsewhere.
/// The only place from which a document's address gets out of the app.
@MainActor final class DocumentRequests {
    /// What the window does. Nothing else here opens anything.
    struct Actions {
        /// Only ever gets `http`, `https` and `mailto`.
        var openOutside: @MainActor (URL) -> Void
        var openTab: @MainActor (URL, _ fragment: String?) -> Void
        /// Gets pictures, video, sound and PDFs only.
        var openInItsProgram: @MainActor (URL) -> Void
        /// Gets folders and all other files. Opening one of those could start a program.
        var showInFinder: @MainActor (URL) -> Void
        /// Asks the owner whether this file or folder, outside of what is open, may be used.
        var ask: @MainActor (URL) async -> Bool
        /// The link leads nowhere.
        var reportMissing: @MainActor (_ href: String) -> Void
    }

    private let files: FileSchemeHandler
    private let actions: Actions
    /// One question at a time, however often a link is clicked.
    private var isAsking = false

    init(files: FileSchemeHandler, actions: Actions) {
        self.files = files
        self.actions = actions
    }

    func follow(_ href: String, document: URL, folder: URL?) async {
        var target = await offMain { LinkTarget(href, document: document, folder: folder) }
        if case .ask(let place, let fragment) = target {
            guard await ask(place) else { return }
            target = await offMain { LinkTarget(allowed: place, fragment: fragment) }
        }
        switch target {
        case .outside(let url): actions.openOutside(url)
        case .text(let file, let fragment): actions.openTab(file, fragment)
        case .viewable(let file): actions.openInItsProgram(file)
        case .folder(let place), .other(let place): actions.showInFinder(place)
        case .missing: actions.reportMissing(href)
        case .refused, .ask: break
        }
    }

    /// True when the page should try again, with the command `retryMedia`.
    func askAccess(_ path: String, document: URL, folder: URL?) async -> Bool {
        switch await files.resolve(path, folder: folder, document: document) {
        case .ask(let file):
            guard await ask(file) else { return false }
            files.allow(file)
            return true
        // It has changed since the page looked.
        case .allow, .missing, .failed:
            return true
        }
    }

    private func ask(_ place: URL) async -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        return await actions.ask(place)
    }

    /// A slow disk must not hold up the window.
    private func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}
