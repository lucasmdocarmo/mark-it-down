import AppKit
import WebKit

/// The one web view of a window, loaded from the files inside the app. It needs an `EditorBridge` from the start.
final class EditorWebView: WKWebView {
    private nonisolated static let start = "mid-app://app/index.html"

    /// The page is the only address a web view may go to. Links are followed by the app, never by the page.
    nonisolated static func mayOpen(_ url: URL?) -> Bool {
        url?.absoluteString == start
    }

    /// What a view loads at first, and again after its page has crashed.
    nonisolated static var startRequest: URLRequest { URLRequest(url: URL(string: start)!) }

    /// `files` serves what documents show from the disk, by default nothing. `loadsWebMedia` can't change later: the policy that keeps
    /// requests from leaving belongs to the page, so another value takes another view.
    init(files: FileSchemeHandler = FileSchemeHandler { _ in nil }, loadsWebMedia: Bool = true) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webRoot = Bundle.main.resourceURL!.appending(path: "web", directoryHint: .isDirectory)
        configuration.setURLSchemeHandler(
            AppSchemeHandler(root: webRoot, loadsWebMedia: loadsWebMedia), forURLScheme: "mid-app")
        configuration.setURLSchemeHandler(files, forURLScheme: "mid-file")
        if loadsWebMedia { configuration.setURLSchemeHandler(WebPictureHandler(), forURLScheme: "mid-web") }
        // What makes a sound needs a click first, whatever a document says.
        configuration.mediaTypesRequiringUserActionForPlayback = .audio
        configuration.preferences.tabFocusesLinks = true
        self.loadsWebMedia = loadsWebMedia
        super.init(frame: .zero, configuration: configuration)
        showTheme()
        // A force click would load a link's site for its preview without asking `mayOpen`.
        allowsLinkPreview = false
        load(Self.startRequest)
    }

    private let loadsWebMedia: Bool

    /// In the page that is shown, and in the one that comes after a crash.
    func showTheme() {
        let theme = "document.documentElement.classList.toggle('darker', \(Theme.current == .darker));"
        let scripts = configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(
            source: "window.loadsWebMedia = \(loadsWebMedia); " + theme, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        evaluateJavaScript(theme)
    }

    required init?(coder: NSCoder) {
        fatalError("made in code only")
    }

    // MARK: For the window (the rest is in Window/WindowWebView.swift)

    /// Files dropped here are the window's to open. The page gets everything else.
    var onFiles: (([URL]) -> Void)?
    /// Who shows the place in the PDF, when the text has one: the window of a TeX file.
    var pdfTarget: () -> AnyObject? = { nil }
    /// The formula under the pointer, which the page says just before its menu opens. Used once.
    var formula: String?
    var onCopy: (String) -> Void = { _ in }

    private func files(_ drag: any NSDraggingInfo) -> [URL] {
        onFiles == nil ? [] : SidebarView.files(on: drag.draggingPasteboard)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingEntered(sender) : .generic
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingUpdated(sender) : .generic
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        files(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = files(sender)
        guard !files.isEmpty else { return super.performDragOperation(sender) }
        onFiles?(files)
        return true
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copyFormula) { return true }
        return mayDo(item.action) ?? super.validateUserInterfaceItem(item)
    }

    // MARK: - Menu

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        Self.removeWaysOut(of: menu)
        addOwnItems(to: menu)
    }

    func addOwnItems(to menu: NSMenu) {
        if let latex = formula {
            formula = nil
            let item = NSMenuItem(title: "Copy as LaTeX", action: #selector(copyFormula), keyEquivalent: "")
            (item.target, item.representedObject) = (self, latex)
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        guard let target = pdfTarget() else { return }
        let item = NSMenuItem(title: "Show in PDF", action: #selector(WindowController.showInPDF), keyEquivalent: "")
        item.target = target
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item)
    }

    @objc private func copyFormula(_ sender: NSMenuItem) {
        if let latex = sender.representedObject as? String { onCopy(latex) }
    }

    /// WebKit names the items it can. Of those only what stays in the page is left, so that one it adds later is not.
    /// "Copy Link" is gone too: a link to a file would be copied as a `mid-app:` address.
    static func removeWaysOut(of menu: NSMenu) {
        let kept = ["Copy", "CopyImage", "Cut", "Paste", "LookUp", "ShowHideMediaControls", "ToggleFullScreen",
                    "ToggleEnhancedFullScreen", "SpeechMenu"]
        for item in menu.items {
            guard let name = item.identifier?.rawValue, name.hasPrefix("WKMenuItemIdentifier") else { continue }
            if !kept.contains(String(name.dropFirst("WKMenuItemIdentifier".count))) { menu.removeItem(item) }
        }
        // No line at either end, and never two in a row.
        for (i, item) in menu.items.enumerated().reversed() where item.isSeparatorItem {
            if i == 0 || i == menu.items.count - 1 || menu.items[i - 1].isSeparatorItem { menu.removeItem(item) }
        }
    }
}
