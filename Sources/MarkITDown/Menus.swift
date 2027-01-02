import AppKit
import MarkITDownCore

/// The menu bar. Actions go to whatever has the keyboard, then to its window, then to the app; an item nobody takes is
/// grey.
@MainActor enum Menus {
    static func main(recents: RecentFolders, saved: SavedFolders) -> NSMenu {
        let bar = NSMenu()
        bar.items = [app(), file(recents, saved), edit(), view(), latex(), go(), window()].map { menu in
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

    private static func file(_ recents: RecentFolders, _ saved: SavedFolders) -> NSMenu {
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = recents
        let kept = NSMenuItem(title: "Saved Folders", action: nil, keyEquivalent: "")
        kept.submenu = NSMenu(title: "Saved Folders")
        kept.submenu?.delegate = saved
        let templates = NSMenuItem(title: "New From Template", action: nil, keyEquivalent: "")
        templates.submenu = menu("New From Template", ["Article", "Report", "Slides", "Letter"].map { name in
            let entry = item(name, #selector(WindowController.newFromTemplate(_:)))
            entry.representedObject = name
            return entry
        })
        return menu("File", [
            item("New File…", #selector(WindowController.newFile), "n"),
            templates,
            item("Open Folder…", #selector(WindowController.openFolder), "o"),
            item("Open Folder in New Window…", #selector(WindowController.openFolderInNewWindow), "o", [.command, .shift]),
            recent,
            item("Save Folder", #selector(WindowController.saveFolder)),
            kept,
            item("Open by Name…", #selector(WindowController.openByName), "p"),
            .separator(),
            item("Close Tab", #selector(WindowController.closeTab), "w"),
            item("Close Window", #selector(NSWindow.performClose), "w", [.command, .shift]),
            .separator(),
            item("Save", #selector(WindowController.saveDocument), "s"),
            item("Export PDF…", #selector(WindowController.exportPDF)),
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
            item("Side by Side", #selector(WindowController.showSide)),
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

    private static func latex() -> NSMenu {
        func choices(_ title: String, _ action: Selector, _ values: [(String, String)]) -> NSMenuItem {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            parent.submenu = menu(title, values.map { name, value in
                let choice = item(name, action)
                choice.representedObject = value
                return choice
            })
            return parent
        }
        return menu("LaTeX", [
            item("Compile", #selector(WindowController.compileTeX), "b"),
            item("Stop Compiling", #selector(WindowController.stopTeX)),
            item("Show in PDF", #selector(WindowController.showInPDF), "j", [.command, .control]),
            .separator(),
            choices("Engine", #selector(WindowController.chooseEngine),
                    [("As the Document Says", "")] + TeXEngine.allCases.map { ($0.title, $0.rawValue) }),
            item("Let Tectonic Download Packages", #selector(WindowController.toggleTectonicDownloads)),
            choices("Compile", #selector(WindowController.chooseTrigger),
                    [("Automatically", TeXTrigger.automatic.rawValue), ("On Save", TeXTrigger.onSave.rawValue),
                     ("By Hand", TeXTrigger.byHand.rawValue)]),
            item("Choose Main File…", #selector(WindowController.chooseMainFile)),
            .separator(),
            choices("Open TeX Files In", #selector(WindowController.chooseTeXOpensIn),
                    [("Contents", ViewMode.contents.rawValue), ("Side by Side", ViewMode.side.rawValue),
                     ("PDF", ViewMode.preview.rawValue)]),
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
    private let names: () -> [FileID: String]

    init(_ folders: @escaping () -> [FileID], names: @escaping () -> [FileID: String] = { [:] }) {
        (self.folders, self.names) = (folders, names)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = items(of: FolderList(current: FileID(URL(filePath: "/")), recents: folders(), names: names()))
    }
}

/// Fills Saved Folders when it opens.
@MainActor final class SavedFolders: NSObject, NSMenuDelegate {
    private let folders: () -> [FileID]
    private let names: () -> [FileID: String]

    init(_ folders: @escaping () -> [FileID], names: @escaping () -> [FileID: String]) {
        (self.folders, self.names) = (folders, names)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = items(of: FolderList(current: FileID(URL(filePath: "/")), favorites: folders(), names: names()))
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No Saved Folders", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.items = [none]
        }
    }
}

/// One for each folder, to open it in the pane in use. The disk is not asked.
@MainActor private func items(of list: FolderList) -> [NSMenuItem] {
    list.entries.map { entry in
        let item = NSMenuItem(title: entry.title, action: #selector(WindowController.openRecent), keyEquivalent: "")
        item.representedObject = entry.folder
        item.toolTip = entry.folder.path
        return item
    }
}
