import MarkITDownCore

/// What `DocumentController` needs of a page. `EditorBridge` is the real one.
@MainActor protocol DocumentPage: AnyObject {
    /// Set by the controller. A window listens to the bridge's `onMessage` and `onEnd` instead.
    var documents: (any DocumentPageObserver)? { get set }
    /// Whether the page crashed or was loaded anew, and `restart` has not been called since.
    var hasEnded: Bool { get }

    func open(_ file: FileID, _ mirror: TextMirror, kind: String, view: ViewState, base: String) async throws
    func close(_ file: FileID) async throws
    func rename(_ old: FileID, to new: FileID) throws
    func setReadOnly(_ file: FileID, _ on: Bool) async throws
    func flush(_ file: FileID) async throws -> Int
    func reload(_ file: FileID, with buffer: TextBuffer, ifStill version: Int) async throws -> Bool
    func view(_ file: FileID) async throws -> ViewState
    /// Loads the page again. It has forgotten every file, and calls made from now on wait for it.
    func restart()
}

@MainActor protocol DocumentPageObserver: AnyObject {
    /// The file's mirror has a change made in the page.
    func pageChanged(_ file: FileID)
    func pageReported(_ view: ViewState, of file: FileID)
    func pageMode(_ mode: ViewMode, of file: FileID)
    /// Not after `restart`, which the caller knows about.
    func pageEnded(_ page: any DocumentPage)
}
