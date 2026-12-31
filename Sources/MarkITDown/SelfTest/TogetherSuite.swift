import AppKit
import MarkITDownCore
import WebKit

/// What only works with the window, the page and the documents together: part of the suite `window`.
@MainActor func checkTogether(_ context: SelfTestContext, _ desk: TestDesk) async throws {
    let long = (1...80).map { "Line \($0) of the text." }.joined(separator: "\n\n")
    try desk.write("""
        # One

        A formula $x^2$ and a [link](guides/ports.md#ports).

        $$
        \\frac{1}{2}
        $$

        ```mermaid
        graph TD; A-->B
        ```

        ```swift
        let needle = 1
        ```

        ![](here.png)

        \(long)

        ## Two

        \(long)

        """, to: "docs/all.md")
    try picture().write(to: desk.file("docs/here.png").url)
    try picture().write(to: desk.file("work/there.png").url)
    let window = desk.window()

    func page(_ script: String) async -> String {
        let answer = try? await window.web.callAsyncJavaScript("return String(\(script))", arguments: [:], in: nil, contentWorld: .page)
        return answer as? String ?? "no answer"
    }
    func until(_ script: String, _ expected: String = "true") async -> String {
        let deadline = ContinuousClock.now + .seconds(15)
        while true {
            let answer = await page(script)
            if answer == expected || ContinuousClock.now > deadline { return answer }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
    func count(_ selector: String) -> String { "document.querySelectorAll('\(selector)').length" }

    // Preview
    await desk.open("docs/all.md", in: window)
    let formulas = await until(count(".katex"), "2")
    context.check("Preview draws formulas", formulas == "2", formulas)
    let diagrams = await until(count(".mid-diagram > svg"), "1")
    context.check("Preview draws a diagram", diagrams == "1", diagrams)
    let buttons = await page(count(".mid-code > pre + .mid-code-buttons"))
    context.check("code has its buttons", buttons == "1", buttons)
    let colors = await until("document.querySelector('.mid-code code span') !== null")
    context.check("code gets its colors beside a diagram", colors == "true", colors)
    let shown = await until("document.querySelector('.mid-block img')?.naturalWidth", "4")
    context.check("a picture of the folder is shown", shown == "4", shown)

    // Outline
    let outline = window.sidebar.outline, tree = window.sidebar.tree
    let hasOutline = await desk.until { outline.headings.map(\.text) == ["One", "Two"] }
    context.check("the outline has the headings", hasOutline, "\(outline.headings)")
    context.check("it stands below the files", outline.frame.minY == tree.frame.maxY && outline.frame.height > 30 && !tree.isHidden,
                  "\(tree.frame) \(outline.frame)")
    window.sidebar.filesButton.performClick(nil)
    context.check("the files can be hidden", tree.isHidden && outline.frame.minY == 44, "\(outline.frame)")
    window.sidebar.filesButton.performClick(nil)
    context.check("and come back", !tree.isHidden && tree.frame.height > 0)
    let line = outline.headings.last?.line ?? -1
    outline.onChoose?(line)
    let went = await desk.until { outline.topLine == line }
    context.check("a click on a heading goes there", went && outline.current == 1, "\(outline.topLine) \(line)")

    // Find
    let finder = window.page.finder
    window.findText(nil)
    finder.field.stringValue = "needle"
    finder.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: finder.field))
    let found = await desk.until { finder.status.stringValue.contains("1") }
    context.check("find works in Preview", found && !finder.canReplace, finder.status.stringValue)
    let marked = await until(count(".mid-found"), "1")
    context.check("the block with the match is marked", marked == "1", marked)
    let bar = finder.frame, text = window.web.frame
    window.window?.contentView?.layoutSubtreeIfNeeded()
    context.check("the find bar stands above the text", window.web.frame.minY == finder.frame.maxY && finder.frame.height > 0, "\(bar) \(text)")
    window.setMode(.contents)
    let replaces = await desk.until { finder.canReplace }
    context.check("replacing is there in Contents", replaces)
    finder.close()
    context.check("closing gives the room back", !window.page.showsFinder && finder.isHidden)

    // Contents has an outline, too
    // The match is still selected, and that is in the code.
    try await window.bridge.reveal(desk.file("docs/all.md"), line: 0)
    await desk.type("# Zero\n\n", in: window)
    let grew = await desk.until { outline.headings.count == 3 }
    context.check("the outline follows typing in Contents", grew, "\(outline.headings.map(\.text))")

    // Open by name
    window.openByName(nil)
    guard let names = window.names else { return context.check("the panel for names opens", false) }
    names.field.stringValue = "ports"
    names.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: names.field))
    let lists = await desk.until { names.files.map(\.lastPathComponent) == ["ports.md"] }
    context.check("it finds a file by name", lists, "\(names.files)")
    names.onOpen?(desk.file("docs/guides/ports.md"), false)
    let opened = await desk.until { window.fileInPage == desk.file("docs/guides/ports.md") }
    context.check("opens it, and goes away", opened && window.names == nil && names.superview == nil, "\(desk.tabs(window))")
    let next = await desk.until { outline.headings.map(\.text) == ["Ports"] }
    context.check("the outline is that of the new file", next, "\(outline.headings)")

    // Switcher
    func key(_ type: NSEvent.EventType, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.window!.windowNumber, context: nil, characters: type == .flagsChanged ? "" : "\t",
                                     charactersIgnoringModifiers: type == .flagsChanged ? "" : "\t", isARepeat: false, keyCode: code)
        if let event { window.window?.sendEvent(event) }
    }
    key(.keyDown, 48, .control)
    key(.flagsChanged, 59, [])
    let switched = await desk.until { window.fileInPage == desk.file("docs/all.md") }
    context.check("⌃Tab goes to the file before", switched, "\(desk.tabs(window))")

    // Links
    let all = desk.file("docs/all.md")
    _ = desk.takeSent()
    window.follow("https://example.com/a", from: all)
    window.follow("nowhere.md", from: all)
    _ = await desk.until { desk.sent.count == 2 }
    let sent = desk.takeSent().sorted()
    context.check("a link to the web goes out, one to nothing is reported",
                  sent.first == "link https://example.com/a" && sent.last?.hasPrefix("tell “nowhere.md”") == true, "\(sent)")
    window.follow("guides/ports.md#ports", from: all)
    let followed = await desk.until { window.fileInPage == desk.file("docs/guides/ports.md") && window.goal == nil }
    context.check("a link to a file of the folder opens a tab", followed && desk.sent.isEmpty, "\(desk.tabs(window)) \(desk.sent)")

    // From outside the folder
    try desk.write("![](../work/there.png)\n", to: "docs/outside.md")
    await desk.open("docs/outside.md", in: window)
    let refused = await until("document.querySelector('.mid-block button') !== null")
    context.check("a picture from outside asks first", refused == "true", refused)
    desk.allows = true
    window.askAccess("../work/there.png", from: desk.file("docs/outside.md"))
    let allowed = await until("document.querySelector('.mid-block img')?.naturalWidth", "4")
    context.check("and is shown once it is allowed", allowed == "4" && desk.sent == ["allow there.png"], "\(allowed) \(desk.sent)")
    let gone = await desk.until { outline.headings.isEmpty }
    context.check("no headings, no outline", gone && outline.frame.height == 0 && window.sidebar.filesButton.isHidden)

    // New files
    let menu = window.sidebar.tree.outline.menu?.items.map(\.title) ?? []
    context.check("the files have a menu with New File", menu == ["New File…"], "\(menu)")
    _ = desk.takeSent()
    desk.names = ["outside.md", "a/b.md", " tool.py "]
    window.sidebar.newFileButton.performClick(nil)
    let made = await desk.until { window.fileInPage == desk.file("docs/tool.py") }
    let named = desk.takeSent()
    context.check("a new file gets the extension that was typed", made && desk.onDisk("docs/tool.py").isEmpty, "\(desk.tabs(window))")
    context.check("a name that is taken or impossible is asked for again",
                  named.count == 3 && named[1].contains("already exists") && named[2].contains("can’t be used"), "\(named)")
    let listed = await desk.until { (0..<tree.outline.numberOfRows).contains { (tree.outline.item(atRow: $0) as? TreeRow)?.name == "tool.py" } }
    context.check("it is listed", listed)
    await desk.open("docs/guides/ports.md", in: window)
    desk.names = ["new.md"]
    window.newFile(nil)
    let beside = await desk.until { window.fileInPage == desk.file("docs/guides/new.md") }
    context.check("from the menu it is made beside the open file", beside, "\(desk.takeSent())")
    context.check("and opens as plain text, also Markdown", window.page.header.mode == .contents)
    await desk.type("# Typed", in: window)
    let typed = await desk.text("docs/guides/new.md", in: window)
    context.check("ready to type in", typed == "# Typed", typed)
    window.newFile(nil)
    let left = await desk.until { desk.sent.count == 1 }
    context.check("Cancel makes nothing", left && window.activeFile == desk.file("docs/guides/new.md"))
    await desk.open("docs/outside.md", in: window)

    // A page that had to be ended
    window.endPage()
    let back = await desk.until(15) { window.page.bar != nil && window.canType }
    context.check("an ended page comes back as plain text", back && window.page.header.mode == .contents, "\(window.page.header.mode)")
    desk.answerBar("Show Preview", in: window)
    let again = await desk.until { window.page.header.mode == .preview && window.page.bar == nil }
    context.check("and Preview can be tried again", again)

    // As it looks with everything in it.
    await desk.open("docs/all.md", in: window)
    let kept = await desk.text("docs/all.md", in: window)
    context.check("the other files kept their text", kept.hasPrefix("# Zero\n\n# One"), String(kept.prefix(30)))
    window.setMode(.preview)
    _ = await until(count(".mid-diagram > svg"), "1")
    window.findText(nil)
    _ = await desk.until { outline.headings.count == 3 && finder.status.stringValue.contains("1") }
    try await Task.sleep(for: .milliseconds(300))
    let pictures = context.supportDirectory.appending(path: "pictures")
    try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
    try await desk.picture(window).representation(using: .png, properties: [:])?.write(to: pictures.appending(path: "together.png"))

    Theme.darker.use()
    let background = "getComputedStyle(document.documentElement).backgroundColor"
    let darker = await until(background, "rgb(10, 10, 10)")
    context.check("the darker theme reaches the page", darker == "rgb(10, 10, 10)", darker)
    try await Task.sleep(for: .milliseconds(200))
    try await desk.picture(window).representation(using: .png, properties: [:])?.write(to: pictures.appending(path: "together-darker.png"))
    Theme.system.use()
    let usual = await until(background + " === 'rgb(10, 10, 10)'", "false")
    context.check("and goes again", usual == "false", usual)
}

/// 4 by 4 points of one color.
@MainActor private func picture() throws -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for x in 0..<4 { for y in 0..<4 { image.setColor(.systemBlue, atX: x, y: y) } }
    return image.representation(using: .png, properties: [:])!
}
