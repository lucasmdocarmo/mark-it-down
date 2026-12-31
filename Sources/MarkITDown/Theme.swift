import AppKit

/// How the app looks. All windows look the same.
enum Theme: String, CaseIterable {
    case system, light, dark, darker

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        case .darker: "Darker"
        }
    }

    /// Nil follows the Mac.
    private var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark, .darker: NSAppearance(named: .darkAqua)
        }
    }

    private static let key = "Theme"

    @MainActor private(set) static var current = Theme.system

    /// The one chosen last time. Not for the self-tests, which must not depend on it.
    @MainActor static func restore() {
        if let saved = UserDefaults.standard.string(forKey: key).flatMap(Theme.init) { saved.use() }
    }

    @MainActor func choose() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        use()
    }

    @MainActor func use() {
        Self.current = self
        NSApp.appearance = appearance
        // From dark to darker the appearance stays the same, so nothing would be drawn again.
        for window in NSApp.windows { window.contentView?.superview?.drawAgain() }
    }
}

extension NSColor {
    /// Behind the text.
    @MainActor static var page: NSColor { Theme.current == .darker ? NSColor(white: 0.04, alpha: 1) : .textBackgroundColor }
    /// Behind tabs, files and bars.
    @MainActor static var chrome: NSColor { Theme.current == .darker ? NSColor(white: 0.08, alpha: 1) : .windowBackgroundColor }
    /// Behind menus and panels, which lie above the rest.
    @MainActor static var panel: NSColor { Theme.current == .darker ? NSColor(white: 0.11, alpha: 1) : .controlBackgroundColor }
}

private extension NSView {
    func drawAgain() {
        needsDisplay = true
        (self as? EditorWebView)?.showTheme()
        subviews.forEach { $0.drawAgain() }
    }
}

extension NSApplication {
    @objc func chooseTheme(_ sender: NSMenuItem) {
        guard let theme = (sender.representedObject as? String).flatMap(Theme.init) else { return }
        theme.choose()
        for item in sender.menu?.items ?? [] { item.state = item === sender ? .on : .off }
    }
}
