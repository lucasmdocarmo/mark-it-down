import AppKit
import MarkITDownCore

/// The menu bar. Actions go to whatever has the keyboard, then to its window, then to the app; an item nobody takes is
/// grey.
@MainActor enum Menus {
    static func main(recents: RecentFolders) -> NSMenu {
        let bar = NSMenu()
        bar.items = [app(), file(recents), edit(), view(), go(), window()].map { menu in
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        return bar
    }

    private static func item(
        _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.items = items
        return menu
    }

    private static func app() -> NSMenu {
        // AppKit fills it once it is told of it.
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        return menu("MarkITDown", [
            item("About MarkITDown", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            services,
            .separator(),
            item("Hide MarkITDown", #selector(NSApplication.hide), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications)),
            .separator(),
            item("Quit MarkITDown", #selector(NSApplication.terminate), "q"),
        ])
    }

    private static func file(_ recents: RecentFolders) -> NSMenu {
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = recents
        return menu("File", [
            item("New File…", #selector(WindowController.newFile), "n"),
            item("Open Folder…", #selector(WindowController.openFolder), "o"),
            item("Open Folder in New Window…", #selector(WindowController.openFolderInNewWindow), "o", [.command, .shift]),
            recent,
            item("Open by Name…", #selector(WindowController.openByName), "p"),
            .separator(),
            item("Close Tab", #selector(WindowController.closeTab), "w"),
            item("Close Window", #selector(NSWindow.performClose), "w", [.command, .shift]),
            .separator(),
            item("Save", #selector(WindowController.saveDocument), "s"),
        ])
    }

    private static func edit() -> NSMenu {
        menu("Edit", [
            item("Undo", #selector(EditorWebView.undo), "z"),
            item("Redo", #selector(EditorWebView.redo), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste), "v"),
            item("Select All", #selector(NSText.selectAll), "a"),
            .separator(),
            item("Find…", #selector(WindowController.findText), "f"),
            item("Find Next", #selector(WindowController.findNextMatch), "g"),
            item("Find Previous", #selector(WindowController.findPreviousMatch), "g", [.command, .shift]),
            item("Use Selection for Find", #selector(WindowController.findSelection), "e"),
        ])
    }

    private static func view() -> NSMenu {
        let theme = NSMenuItem(title: "Theme", action: nil, keyEquivalent: "")
        theme.submenu = menu("Theme", Theme.allCases.map {
            let choice = item($0.title, #selector(NSApplication.chooseTheme))
            choice.representedObject = $0.rawValue
            choice.state = $0 == Theme.current ? .on : .off
            return choice
        })
        let splits = WindowController.splits.map { count, title in
            let choice = item(title, #selector(WindowController.splitWindow), "\(count)", [.command, .option])
            choice.tag = count
            return choice
        }
        return menu("View", [
            item("Contents", #selector(WindowController.showContents)),
            item("Preview", #selector(WindowController.showPreview)),
            item("Switch Between Contents and Preview", #selector(WindowController.toggleMode), "/"),
            .separator(),
            item("Read Only", #selector(WindowController.toggleReadOnly)),
            .separator(),
            item("Hide Sidebar", #selector(WindowController.toggleSidebar), "s", [.command, .control]),
            item("Show All Files", #selector(WindowController.toggleAllFiles)),
            item("Show Hidden Files", #selector(WindowController.toggleHiddenFiles), ".", [.command, .shift]),
            .separator(),
        ] + splits + [
            .separator(),
            theme,
        ])
    }

    private static func go() -> NSMenu {
        func key(_ code: Int) -> String { String(UnicodeScalar(code)!) }
        return menu("Go", [
            item("Switch Folder…", #selector(WindowController.switchFolder), "o", [.command, .control]),
            item("Previous Folder", #selector(WindowController.showPreviousFolder), key(NSLeftArrowFunctionKey), [.command, .control]),
            .separator(),
            item("Next Tab", #selector(WindowController.showNextTab), "]", [.command, .shift]),
            item("Previous Tab", #selector(WindowController.showPreviousTab), "[", [.command, .shift]),
            item("Files in This Pile", #selector(WindowController.showPile), key(NSDownArrowFunctionKey), [.command, .option]),
        ])
    }

    private static func window() -> NSMenu {
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize), "m"),
            item("Zoom", #selector(NSWindow.performZoom)),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront)),
        ])
    }
}

/// Fills Open Recent when it opens.
@MainActor final class RecentFolders: NSObject, NSMenuDelegate {
    private let folders: () -> [FileID]

    init(_ folders: @escaping () -> [FileID]) { self.folders = folders }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let entries = FolderList(current: FileID(URL(filePath: "/")), recents: folders()).entries
        menu.items = entries.map { entry in
            let title = entry.parent.map { "\(entry.name) — \($0)" } ?? entry.name
            let item = NSMenuItem(title: title, action: #selector(WindowController.openRecent), keyEquivalent: "")
            item.representedObject = entry.folder
            item.toolTip = entry.folder.path
            return item
        }
    }
}
