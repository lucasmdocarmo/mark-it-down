import AppKit
import MarkITDownCore

/// What there is to see while no folder is open.
@MainActor final class StartWindowController: NSWindowController, NSMenuItemValidation {
    private unowned let app: AppController
    let openButton = NSButton(title: "Open Folder…", target: nil, action: #selector(openFolder))
    private(set) var saved: [NSButton] = []
    private(set) var recents: [NSButton] = []

    init(app: AppController) {
        self.app = app
        let window = AppWindow(contentRect: WindowController.firstFrame)
        window.title = "MarkITDown"
        super.init(window: window)
        window.setFrame(window.frame.fitted(to: NSScreen.screens.map(\.visibleFrame)), display: false)
        let content = StartView()
        content.onFiles = { [unowned self] files in files.first.map { self.app.openFolder($0, in: nil) } }
        window.contentView = content

        let title = NSTextField(labelWithString: "Open a folder to read and edit its files.")
        title.textColor = .secondaryLabelColor
        openButton.target = self
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large
        openButton.keyEquivalent = "\r"
        let column = NSStackView(views: [title, openButton])
        column.orientation = .vertical
        column.spacing = 18

        let session = app.session, kept = Array(session.favorites.prefix(8))
        let folders = FolderList(current: FileID(URL(filePath: "/")), favorites: kept,
                                 recents: Array(session.recents.filter { !kept.contains($0) }.prefix(8)),
                                 names: session.folderNames).entries
        saved = folders.filter(\.isFavorite).map(button)
        recents = folders.filter { !$0.isFavorite }.map(button)
        var above: NSView = openButton
        for (title, buttons) in [("Saved Folders", saved), ("Recent", recents)] where !buttons.isEmpty {
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 11, weight: .medium)
            heading.textColor = .secondaryLabelColor
            let list = NSStackView(views: [heading] + buttons)
            list.orientation = .vertical
            list.alignment = .leading
            list.spacing = 8
            column.setCustomSpacing(32, after: above)
            column.addArrangedSubview(list)
            above = list
        }
        column.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
        ])
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    private func button(for folder: FolderList.Entry) -> NSButton {
        let button = NSButton(title: folder.name, target: self, action: #selector(openRecentFolder))
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.lineBreakMode = .byTruncatingMiddle
        button.contentTintColor = .labelColor
        button.toolTip = folder.folder.path
        button.identifier = NSUserInterfaceItemIdentifier(folder.folder.path)
        button.setAccessibilityLabel("Open folder \(folder.name)")
        return button
    }

    @objc func openFolder(_ sender: Any?) {
        app.outside.chooseFolder(window) { [weak self] in self?.app.openFolder($0, in: nil) }
    }

    /// ⌘W. There are no tabs here.
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }

    @objc func openRecent(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? FileID { app.openFolder(folder.url, in: nil) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(closeTab) { item.title = "Close Window" }
        return true
    }

    @objc private func openRecentFolder(_ button: NSButton) {
        if let path = button.identifier?.rawValue { app.openFolder(URL(filePath: path), in: nil) }
    }
}

private final class StartView: NSView {
    var onFiles: ([URL]) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.page.setFill()
        bounds.fill()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        SidebarView.files(on: sender.draggingPasteboard).isEmpty ? [] : .generic
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = SidebarView.files(on: sender.draggingPasteboard)
        if !files.isEmpty { onFiles(files) }
        return !files.isEmpty
    }
}
