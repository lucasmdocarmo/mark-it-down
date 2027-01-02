import AppKit
import MarkITDownCore
import UniformTypeIdentifiers

/// All that reaches beyond the app's own views, or waits for the owner's answer. Tests put functions of their own here,
/// so that they open nothing and ask nobody.
@MainActor struct Outside {
    var openInDefaultApp: (URL) -> Void
    /// An address on the web or for mail, after a click on it.
    var openLink: (URL) -> Void
    var showInFinder: (URL) -> Void
    var copy: (String) -> Void
    var bringForward: (NSWindow) -> Void
    var chooseFolder: (NSWindow?, @escaping @MainActor (URL) -> Void) -> Void
    var ask: (UnsavedQuestion, NSWindow?) async -> UnsavedQuestion.Answer
    /// Whether a document may show or open this, which is outside the open folder.
    var allow: (URL, NSWindow?) async -> Bool
    /// The name for a new file in this folder, or nil. Starts with the given name, and says what was wrong with it.
    var nameFile: @MainActor (URL, String, String?, NSWindow?) async -> String?
    var tell: (String, NSWindow?) -> Void
    /// What to call a saved folder, starting with what it is called now. Empty for its own name, nil to leave it.
    var nameFolder: @MainActor (String, NSWindow?) async -> String?
    /// Where to save a copy of a PDF, starting with this name, or nil. The panel says what is wrong with the PDF, if
    /// anything is, and asks before it replaces a file.
    var savePDF: @MainActor (String, String?, NSWindow?) async -> URL?
    /// The main file of a TeX project, picked from this folder, or nil.
    var chooseMain: @MainActor (URL, NSWindow?) async -> URL?
    /// The name for a new project of this kind in this folder, or nil. Like `nameFile`, it says what was wrong.
    var nameProject: @MainActor (URL, String, String, String?, NSWindow?) async -> String?
    /// Where to make a new project, when no folder is open. Starts with this name; nil to give up.
    var chooseProject: @MainActor (String, NSWindow?) async -> URL?

    static let mac = Outside(
        openInDefaultApp: { NSWorkspace.shared.open($0) },
        openLink: { NSWorkspace.shared.open($0) },
        showInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        copy: {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        },
        bringForward: { $0.makeKeyAndOrderFront(nil) },
        chooseFolder: { window, chosen in
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.prompt = "Open"
            panel.message = "Choose a folder of Markdown or text files."
            let finish = { (response: NSApplication.ModalResponse) in
                if response == .OK, let url = panel.url, url.isFileURL { chosen(url) }
            }
            if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { panel.begin(completionHandler: finish) }
        },
        ask: { question, window in
            let alert = question.alert()
            guard let window else { return UnsavedQuestion.answer(to: alert.runModal()) }
            return UnsavedQuestion.answer(to: await alert.beginSheetModal(for: window))
        },
        allow: { place, window in
            let alert = NSAlert()
            alert.messageText = "This document wants to use “\(place.lastPathComponent.onOneLine)”, which is outside the open folder."
            alert.informativeText = place.path.onOneLine
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Allow")
            guard let window else { return alert.runModal() == .alertSecondButtonReturn }
            return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
        },
        nameFile: { folder, name, problem, window in
            let alert = NSAlert(), field = NSTextField(string: name)
            alert.messageText = "New file in “\(folder.lastPathComponent.onOneLine)”"
            alert.informativeText = problem ?? "Type the name with the extension you want, such as notes.md, data.json or script.py."
            alert.addButton(withTitle: "Create")
            alert.addButton(withTitle: "Cancel")
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            field.setAccessibilityLabel("File name")
            alert.accessoryView = field
            alert.layout()
            // All of it is selected, so typing replaces the extension, too.
            alert.window.initialFirstResponder = field
            let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            return answer == .alertFirstButtonReturn ? field.stringValue : nil
        },
        tell: { message, window in
            let alert = NSAlert()
            alert.messageText = message
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
        },
        nameFolder: { now, window in
            let alert = NSAlert(), field = NSTextField(string: now)
            alert.messageText = "Rename “\(now.onOneLine)”"
            alert.informativeText = "Only MarkITDown calls it so; the folder keeps its name. Leave it empty to show that one."
            alert.addButton(withTitle: "Rename")
            alert.addButton(withTitle: "Cancel")
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            field.setAccessibilityLabel("Folder name")
            alert.accessoryView = field
            alert.layout()
            alert.window.initialFirstResponder = field
            let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            return answer == .alertFirstButtonReturn ? field.stringValue : nil
        },
        savePDF: { name, note, window in
            let panel = NSSavePanel()
            panel.message = note ?? ""
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            let answer = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            return answer == .OK ? panel.url : nil
        },
        chooseMain: { folder, window in
            let panel = NSOpenPanel()
            panel.directoryURL = folder
            panel.allowedContentTypes = ["tex", "ltx"].compactMap { UTType(filenameExtension: $0) }
            panel.message = "Choose the main file of this project, the one TeX is to start with."
            panel.prompt = "Choose"
            let answer = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            return answer == .OK ? panel.url : nil
        },
        nameProject: { folder, kind, name, problem, window in
            let alert = NSAlert(), field = NSTextField(string: name)
            alert.messageText = "New \(kind.lowercased()) in “\(folder.lastPathComponent.onOneLine)”"
            alert.informativeText = problem ?? "Type a name for the folder that is made for it."
            alert.addButton(withTitle: "Create")
            alert.addButton(withTitle: "Cancel")
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            field.setAccessibilityLabel("Folder name")
            alert.accessoryView = field
            alert.layout()
            alert.window.initialFirstResponder = field
            let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            return answer == .alertFirstButtonReturn ? field.stringValue : nil
        },
        chooseProject: { name, window in
            let panel = NSSavePanel()
            panel.message = "Choose a place for the new folder. Nothing that is there is replaced."
            panel.prompt = "Create"
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            let answer = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            return answer == .OK ? panel.url : nil
        })
}

/// What to do before text that is not saved goes away.
struct UnsavedQuestion: Equatable {
    enum Answer { case save, discard, cancel }

    let files: [FileID]

    @MainActor func alert() -> NSAlert {
        let alert = NSAlert()
        let names = files.map(\.url.lastPathComponent)
        alert.messageText = names.count == 1
            ? "Do you want to save the changes to “\(names[0])”?"
            : "Do you want to save the changes to \(names.count) files?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        // In this order `answer(to:)` reads them.
        alert.addButton(withTitle: names.count == 1 ? "Save" : "Save All")
        alert.addButton(withTitle: "Cancel")
        let discard = alert.addButton(withTitle: "Don’t Save")
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        if names.count > 1 { alert.accessoryView = list() }
        return alert
    }

    static func answer(to response: NSApplication.ModalResponse) -> Answer {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertThirdButtonReturn: .discard
        // Also when the sheet goes away without an answer.
        default: .cancel
        }
    }

    @MainActor private func list() -> NSView {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 0))
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 2, height: 4)
        let line = NSMutableParagraphStyle()
        line.lineBreakMode = .byTruncatingMiddle
        line.paragraphSpacing = 3
        let lines = NSMutableAttributedString()
        for file in files {
            let folder = file.url.deletingLastPathComponent().lastPathComponent.onOneLine
            let end = file == files.last ? "" : "\n"
            lines.append(NSAttributedString(string: file.url.lastPathComponent.onOneLine, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]))
            lines.append(NSAttributedString(string: "  \(folder)\(end)", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        lines.addAttribute(.paragraphStyle, value: line, range: NSRange(location: 0, length: lines.length))
        text.textStorage?.setAttributedString(lines)
        text.setAccessibilityLabel("Files with changes that are not saved")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: min(CGFloat(files.count) * 19 + 8, 160)))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.sizeToFit()
        return scroll
    }
}

/// What a double-click does with a file that isn't text.
enum FileOpening: Equatable {
    case inDefaultApp
    /// It could run something, or no app opens it. Starting it is left to the owner.
    case showInFinder

    /// `types` are what its name says and what macOS says of the file itself. An alias can lead to anything, whatever it
    /// is called.
    static func of(name: String, types: [UTType], isAlias: Bool, isExecutable: Bool, hasApp: Bool) -> FileOpening {
        let runs = isAlias || isExecutable || !hasApp
            || types.contains { type in runnableTypes.contains(where: type.conforms) }
            || runnableExtensions.contains((name as NSString).pathExtension.lowercased())
        return runs ? .showInFinder : .inDefaultApp
    }

    private static let runnableTypes: [UTType] = [
        .application, .executable, .script, .diskImage, .bundle,
        .internetLocation, .symbolicLink, .aliasFile,
    ]

    /// What macOS has no such type for, or only if some other app is installed.
    private static let runnableExtensions: Set<String> = [
        // Programs, and documents that Terminal, Automator or Script Editor would run.
        "app", "command", "tool", "terminal", "workflow", "action", "definition", "scpt", "scptd", "applescript", "osax", "jar", "jnlp", "exe",
        "msi", "bat", "cmd", "com", "ps1", "vbs", "wsf", "shortcut",
        // Installers and what changes the system.
        "pkg", "mpkg", "xip", "mobileconfig", "configprofile", "prefpane", "saver", "kext", "dext", "systemextension",
        "qlgenerator", "appex", "service", "safariextz", "crx", "xpi", "vsix",
        // Disk images.
        "dmg", "iso", "img", "cdr", "sparseimage", "sparsebundle", "toast",
        // Addresses that can lead to any app.
        "webloc", "inetloc", "fileloc", "url", "ftploc", "afploc", "vncloc",
    ]

    /// Asks the disk, so not for the main thread.
    static func of(_ file: FileID) -> FileOpening {
        var info = stat()
        guard stat(file.path, &info) == 0,
              let values = try? file.url.resourceValues(forKeys: [.isAliasFileKey, .contentTypeKey]) else { return .showInFinder }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        return of(name: file.url.lastPathComponent, types: [UTType(filenameExtension: file.url.pathExtension), values.contentType].compactMap(\.self),
                  isAlias: values.isAliasFile ?? true,
                  // Folders always have the bit.
                  isExecutable: !isFolder && info.st_mode & 0o111 != 0,
                  hasApp: NSWorkspace.shared.urlForApplication(toOpen: file.url) != nil)
    }
}

extension NSRect {
    /// Moved and, where it must be, made smaller, to lie wholly on the screen it is on most, else on the first one.
    func fitted(to screens: [NSRect]) -> NSRect {
        func shared(_ screen: NSRect) -> CGFloat {
            let part = intersection(screen)
            return part.width * part.height
        }
        guard let first = screens.first else { return self }
        let screen = screens.dropFirst().reduce(first) { shared($1) > shared($0) ? $1 : $0 }
        let size = NSSize(width: Swift.min(width, screen.width), height: Swift.min(height, screen.height))
        return NSRect(x: Swift.min(Swift.max(minX, screen.minX), screen.maxX - size.width),
                      y: Swift.min(Swift.max(minY, screen.minY), screen.maxY - size.height),
                      width: size.width, height: size.height)
    }
}
