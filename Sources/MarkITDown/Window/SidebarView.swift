import AppKit
import MarkITDownCore

/// What the owner did in the sidebar. The sidebar changes nothing by itself: give it the new state afterwards.
@MainActor protocol SidebarDelegate: AnyObject {
    /// `isText` is false for what only Show All Files lists; that belongs in its default app, and
    /// `permanent` is always true.
    func sidebar(_ sidebar: SidebarView, open file: FileID, isText: Bool, permanent: Bool)
    func sidebar(_ sidebar: SidebarView, didSetExpanded folder: FileID, _ isExpanded: Bool)
    func sidebar(_ sidebar: SidebarView, choose folder: FileID, inNewWindow: Bool)
    func sidebar(_ sidebar: SidebarView, setFavorite folder: FileID, _ isFavorite: Bool)
    /// Of a folder that no longer exists: from the saved folders and the recent ones.
    func sidebar(_ sidebar: SidebarView, forget folder: FileID)
    /// Of a saved folder: the owner gives it a name.
    func sidebar(_ sidebar: SidebarView, rename folder: FileID)
    /// A saved folder that is gone: the owner shows where it is now.
    func sidebar(_ sidebar: SidebarView, locate folder: FileID)
    /// Nil is the shown folder itself.
    func sidebar(_ sidebar: SidebarView, newFileIn folder: FileID?)
    func sidebarOpenFolder(_ sidebar: SidebarView, inNewWindow: Bool)
}

/// The shown folder's name, which opens the folder menu, its files, and the headings of the shown document.
@MainActor final class SidebarView: NSView {
    weak var delegate: SidebarDelegate?
    let folderButton = NSButton()
    private let chevron = NSImageView()
    /// That of the pane in use.
    private(set) var tree: FolderTreeView
    let outline = OutlineView()
    /// Hides the files to give the outline their room. Only there with an outline.
    let filesButton = NSButton()
    let newFileButton = NSButton()
    /// The star for the shown folder.
    let saveButton = NSButton()
    /// What the star shows. Nil before it was first made.
    private var isStarred: Bool?
    private var hidesFiles = false
    /// Shown by the container, as it is wider than the sidebar can be.
    let folderMenu: FolderMenu
    /// For the container. `permanent` as in the delegate.
    var onPick: ((_ permanent: Bool) -> Void)?
    var onFolderButton: (() -> Void)?
    var onEscape: (() -> Void)?

    var folders: FolderList {
        didSet {
            folderMenu.list = folders
            showName()
        }
    }

    init(folders: FolderList, tree: FolderTreeView = FolderTreeView(), folderMenu: FolderMenu? = nil) {
        self.folders = folders
        self.tree = tree
        self.folderMenu = folderMenu ?? FolderMenu(list: folders)
        super.init(frame: .zero)

        folderButton.isBordered = false
        folderButton.alignment = .left
        folderButton.font = .systemFont(ofSize: 13, weight: .medium)
        folderButton.lineBreakMode = .byTruncatingMiddle
        folderButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folderButton.imagePosition = .imageLeading
        folderButton.imageHugsTitle = true
        folderButton.target = self
        folderButton.action = #selector(folderButtonPressed)
        folderButton.setAccessibilityRole(.popUpButton)
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.setAccessibilityElement(false)

        tree.delegate = self
        self.folderMenu.delegate = self
        filesButton.isBordered = false
        filesButton.contentTintColor = .secondaryLabelColor
        filesButton.target = self
        filesButton.action = #selector(toggleFiles)
        newFileButton.isBordered = false
        newFileButton.contentTintColor = .secondaryLabelColor
        newFileButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newFileButton.toolTip = "New File"
        newFileButton.setAccessibilityLabel("New File")
        newFileButton.target = self
        newFileButton.action = #selector(makeFile)
        saveButton.isBordered = false
        saveButton.target = self
        saveButton.action = #selector(toggleSaved)
        outline.onResize = { [unowned self] in placeLists() }
        [folderButton, chevron, saveButton, filesButton, newFileButton, tree, outline].forEach(addSubview)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sidebar")
        showName()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    private func showName() {
        let url = folders.current.url, name = folders.names[folders.current] ?? url.lastPathComponent
        folderButton.title = name
        folderButton.toolTip = url.path
        folderButton.setAccessibilityLabel("Folder \(name), switch folder")
        showStar(folders.favorites.contains(folders.current))
        placeHeader()
    }

    /// Only when it changes, as the folders are set again at each change of the session.
    private func showStar(_ isSaved: Bool) {
        guard isSaved != isStarred else { return }
        isStarred = isSaved
        let label = isSaved ? "Remove from Saved Folders" : "Save Folder"
        saveButton.image = NSImage(systemSymbolName: isSaved ? "star.fill" : "star", accessibilityDescription: nil)
        saveButton.contentTintColor = isSaved ? .controlAccentColor : .secondaryLabelColor
        saveButton.toolTip = label
        saveButton.setAccessibilityLabel(label)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeLists()
    }

    private func placeLists() {
        let top: CGFloat = 44, width = max(bounds.width - hairline, 0), room = max(bounds.height - top, 0)
        let hasOutline = outline.fittingHeight > 0
        filesButton.isHidden = !hasOutline
        let isTreeHidden = hasOutline && hidesFiles
        if tree.superview === self { tree.isHidden = isTreeHidden }
        // Beside files it gets less than half.
        let height = min(outline.fittingHeight, isTreeHidden ? room : (room * 0.45).rounded())
        // A pane beside the first has given its tree to the first one's sidebar, which places it.
        if tree.superview === self { tree.frame = NSRect(x: 0, y: top, width: width, height: room - height) }
        outline.frame = NSRect(x: 0, y: isTreeHidden ? top : top + room - height, width: width, height: height)
        let label = hidesFiles ? "Show Files" : "Hide Files"
        filesButton.image = NSImage(systemSymbolName: hidesFiles ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
                                    accessibilityDescription: nil)
        filesButton.toolTip = label
        filesButton.setAccessibilityLabel(label)
        placeHeader()
    }

    /// Puts the tree of another pane where the one shown is.
    func use(_ tree: FolderTreeView) {
        guard tree !== self.tree else { return }
        let hadKeyboard = (window?.firstResponder as? NSView)?.isDescendant(of: self.tree) == true
        self.tree.delegate = nil
        replaceSubview(self.tree, with: tree)
        self.tree = tree
        tree.delegate = self
        placeLists()
        if hadKeyboard { window?.makeFirstResponder(tree.outline) }
        // The disk may have changed while it was not shown.
        tree.refresh()
    }

    @objc private func makeFile() { delegate?.sidebar(self, newFileIn: nil) }

    @objc private func toggleSaved() {
        delegate?.sidebar(self, setFavorite: folders.current, !folders.favorites.contains(folders.current))
    }

    @objc private func toggleFiles() {
        hidesFiles.toggle()
        if hidesFiles, let focus = window?.firstResponder as? NSView, focus.isDescendant(of: tree) {
            window?.makeFirstResponder(outline.table)
        }
        placeLists()
    }

    private func placeHeader() {
        let width = min(ceil(folderButton.intrinsicContentSize.width) + 2, max(bounds.width - 12 - 24 - (filesButton.isHidden ? 56 : 84), 0))
        folderButton.frame = NSRect(x: 12, y: 8, width: width, height: 28)
        chevron.frame = NSRect(x: 12 + width, y: 16, width: 12, height: 12)
        newFileButton.frame = NSRect(x: bounds.width - 34, y: 9, width: 26, height: 26)
        filesButton.frame = NSRect(x: bounds.width - 62, y: 9, width: 26, height: 26)
        // Takes the place of that one while it is not there.
        saveButton.frame = NSRect(x: bounds.width - (filesButton.isHidden ? 62 : 90), y: 9, width: 26, height: 26)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.chrome.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - hairline, y: 0, width: hairline, height: bounds.height).fill()
    }

    @objc private func folderButtonPressed() { onFolderButton?() }

    // MARK: Dropping a folder

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        Self.files(on: sender.draggingPasteboard).isEmpty ? [] : .generic
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let files = Self.files(on: sender.draggingPasteboard)
        guard !files.isEmpty else { return false }
        open(dropped: files)
        return true
    }

    /// Files of this Mac only, and read without touching the disk.
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            guard let url = item.string(forType: .fileURL).flatMap(URL.init(string:)), url.isFileURL,
                  ["", "localhost"].contains(url.host() ?? "") else { return nil }
            return url
        }
    }

    /// The first folder among them. The disk may be slow, so it is asked elsewhere.
    private func open(dropped files: [URL]) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let folders = files.lazy.map { FileID(($0 as NSURL).filePathURL ?? $0) }
            guard let folder = folders.first(where: FolderMenu.isFolder) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.delegate?.sidebar(self, choose: folder, inNewWindow: false)
            }
        }
    }
}

extension SidebarView: FolderTreeDelegate, FolderMenuDelegate {
    func folderTree(_ tree: FolderTreeView, open file: FileID, isText: Bool, permanent: Bool) {
        onPick?(permanent)
        delegate?.sidebar(self, open: file, isText: isText, permanent: permanent)
    }

    func folderTree(_ tree: FolderTreeView, didSetExpanded folder: FileID, _ isExpanded: Bool) {
        delegate?.sidebar(self, didSetExpanded: folder, isExpanded)
    }

    func folderTree(_ tree: FolderTreeView, newFileIn folder: FileID?) { delegate?.sidebar(self, newFileIn: folder) }

    func folderTreeDidCancel(_ tree: FolderTreeView) { onEscape?() }

    func folderMenu(_ menu: FolderMenu, choose folder: FileID, inNewWindow: Bool) {
        delegate?.sidebar(self, choose: folder, inNewWindow: inNewWindow)
    }

    func folderMenu(_ menu: FolderMenu, setFavorite folder: FileID, _ isFavorite: Bool) {
        delegate?.sidebar(self, setFavorite: folder, isFavorite)
    }

    func folderMenu(_ menu: FolderMenu, forget folder: FileID) { delegate?.sidebar(self, forget: folder) }

    func folderMenu(_ menu: FolderMenu, rename folder: FileID) { delegate?.sidebar(self, rename: folder) }

    func folderMenu(_ menu: FolderMenu, locate folder: FileID) { delegate?.sidebar(self, locate: folder) }

    func folderMenuOpenFolder(_ menu: FolderMenu, inNewWindow: Bool) {
        delegate?.sidebarOpenFolder(self, inNewWindow: inNewWindow)
    }
}
