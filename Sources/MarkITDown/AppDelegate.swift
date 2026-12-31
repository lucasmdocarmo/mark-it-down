import AppKit
import MarkITDownCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launch: Launch
    private var app: AppController?
    private var recents: RecentFolders?

    init(launch: Launch) {
        self.launch = launch
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if case .selfTest(let suite, let supportDirectory) = launch {
            // `_exit` is the only way out that skips the handler failing an unfinished run.
            Task { _exit(await runSelfTest(suite, supportDirectory: supportDirectory)) }
            return
        }
        Theme.restore()
        let support = URL.applicationSupportDirectory.appending(path: "MarkITDown", directoryHint: .isDirectory)
        let recovery = RecoveryStore(directory: support.appending(path: "Recovery", directoryHint: .isDirectory))
        let store = SessionStore(directory: support)
        let app = AppController(session: store.load(), documents: DocumentController(recovery: recovery), store: store)
        self.app = app
        let recents = RecentFolders { [unowned app] in app.session.recents }
        self.recents = recents
        let menu = Menus.main(recents: recents)
        NSApp.mainMenu = menu
        NSApp.servicesMenu = menu.items.first?.submenu?.item(withTitle: "Services")?.submenu
        NSApp.windowsMenu = menu.items.last?.submenu
        app.showWindows()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // A suite may close its windows and carry on.
        if case .app = launch { true } else { false }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app, app.hasOpenFiles else { return .terminateNow }
        // The first one still waits for its answer, and gets it.
        if app.isQuitting { return .terminateCancel }
        Task { sender.reply(toApplicationShouldTerminate: await app.mayQuit()) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { app?.save(now: true) }

    func applicationDidBecomeActive(_ notification: Notification) { app?.lookAtDisk() }
}

@MainActor func makeWindow(showing view: NSView) -> NSWindow {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered,
        defer: false)
    window.isReleasedWhenClosed = false
    window.title = "MarkITDown"
    window.contentView = view
    return window
}
