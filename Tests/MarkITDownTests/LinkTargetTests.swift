import AppKit
import Foundation
import Testing
@testable import MarkITDown
import MarkITDownCore

// MARK: - What an address says

@Test(arguments: [
    ("https://example.com/a?b#c", "https://example.com/a?b#c"), ("HTTP://example.com", "HTTP://example.com"),
    ("  https://example.com/ ", "https://example.com/"), ("//example.com/a", "https://example.com/a"),
    ("https://example.com/a b", "https://example.com/a%20b"), ("https://127.0.0.1:8443/", "https://127.0.0.1:8443/"),
    ("mailto:a@example.com?subject=Hi%20there&body=a%0D%0Ab", "mailto:a@example.com?subject=Hi%20there&body=a%0D%0Ab"),
])
func webAndMailAddressesGoOutside(href: String, address: String) {
    #expect(LinkAddress(href) == .outside(URL(string: address)!))
}

@Test(arguments: [
    "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "java\tscript:alert(1)", "\u{1}javascript:alert(1)",
    "data:text/html,x", "file:///etc/hosts", "FILE:///etc/hosts", "mid-app://app/index.html", "mid-file://d1/a.png", "blob:x",
    "about:blank", "ftp://example.com/", "tel:123", "x-apple.systempreferences:x", "shortcuts://run", "vscode://file/x", "ssh://x", "C:\\x.md",
    "https:example.com", "https:///example.com", "https://", "https://name@example.com/", "https://name:word@example.com/", "https://@example.com/",
    "https://good.example\\@example.com/", "https:\\\\example.com", "https://example.com/\u{0}", "https://exa mple.com/",
    "mailto:", "mailto:a@example.com?attach=/etc/hosts", "mailto:a@example.com%0D%0ABcc:b@example.com",
    "", " ", "#part", "a\u{0}.md", "a%00.md", "a\u{202E}dm.exe", "a%E2%80%AEdm.exe", "a%0Ab.md",
])
func anythingElseWithASchemeOrAHiddenPartIsRefused(href: String) {
    #expect(LinkAddress(href) == .refused)
}

@Test(arguments: ["a.md", "a b.md", "a%20b.md", "../a.md", "%2e%2e/a.md", "/a/b.md", "a.md#part", "javascript%3Aalert(1)", "./a: b.md", "fran\u{E7}ais.md"])
func theRestIsAPath(href: String) {
    #expect(LinkAddress(href) == .path(href))
}

// MARK: - What is there

private struct Disk {
    let temporary = try! TemporaryFolder()
    let open: URL, out: URL, document: URL

    init() throws {
        open = try temporary.folder("Open")
        _ = try temporary.folder("Open/docs")
        out = try temporary.folder("Out")
        document = try temporary.file("Open/docs/a.md")
    }

    func target(_ href: String, folder: Bool = true) -> LinkTarget {
        LinkTarget(href, document: document, folder: folder ? open : nil)
    }
    func file(_ name: String) throws -> URL { FileID(try temporary.file(name)).url }
}

@Test func textOpensInATabWithItsPart() throws {
    let disk = try Disk()
    let b = try disk.file("Open/docs/b.md"), spaced = try disk.file("Open/c d.md"), marked = try disk.file("Open/docs/e#f.md")
    #expect(disk.target("b.md") == .text(b, fragment: nil))
    #expect(disk.target("b.md#part-2") == .text(b, fragment: "part-2"))
    #expect(disk.target("../c%20d.md#x") == .text(spaced, fragment: "x"))
    #expect(disk.target("%2e%2e/c d.md") == .text(spaced, fragment: nil))
    #expect(disk.target("e#f.md") == .text(marked, fragment: nil))
    #expect(disk.target("e%23f.md") == .text(marked, fragment: nil))
    #expect(disk.target(try disk.file("Open/run.command").path) == .text(FileID(disk.open.appending(path: "run.command")).url, fragment: nil))
    #expect(disk.target("none.md") == .missing)
}

@Test func otherFilesAreToldApartByWhatCouldRun() throws {
    let disk = try Disk()
    for name in ["a.png", "a.mp4", "a.mp3", "a.pdf"] {
        #expect(disk.target(name) == .missing)
        #expect(disk.target("docs/../" + name, folder: false) == .missing)
        let file = try disk.file("Open/docs/" + name)
        #expect(disk.target(name) == .viewable(file))
    }
    let archive = try disk.file("Open/docs/a.zip")
    // Opened by its name it would start whatever it leads to.
    for name in ["alias.pdf", "alias.md"] {
        let alias = disk.open.appending(path: "docs/" + name)
        try URL.writeBookmarkData(archive.bookmarkData(options: .suitableForBookmarkFile), to: alias)
        #expect(disk.target(name) == .other(FileID(alias).url), "\(name)")
    }
    #expect(disk.target("a.zip") == .other(archive))
    let app = try disk.temporary.folder("Open/docs/Run.app"), movie = try disk.temporary.folder("Open/docs/x.mp4")
    #expect(disk.target("Run.app") == .other(FileID(app).url))
    #expect(disk.target("x.mp4") == .folder(FileID(movie).url))
    #expect(disk.target("../docs/") == .folder(FileID(disk.open.appending(path: "docs")).url))
    #expect(disk.target("..") == .folder(FileID(disk.open).url))
}

@Test func whatIsOutsideAsksFirst() throws {
    let disk = try Disk()
    let x = try disk.file("Out/x.md"), beside = try disk.file("Open/y.md")
    for href in ["../../Out/x.md#p", "%2e%2e/%2E%2E/Out/x.md#p", "..%2f../Out/x.md#p", x.path + "#p"] {
        #expect(disk.target(href) == .ask(x, fragment: "p"))
    }
    #expect(disk.target("../../Out") == .ask(FileID(disk.out).url, fragment: nil))
    #expect(disk.target("../..") == .ask(FileID(disk.temporary.url).url, fragment: nil))
    // Without an open folder only the document's own counts.
    #expect(disk.target("../y.md", folder: false) == .ask(beside, fragment: nil))
    // A link inside leads out, and the question is about where it leads.
    _ = try disk.temporary.link("Open/docs/way", to: disk.out)
    #expect(disk.target("way/x.md") == .ask(x, fragment: nil))
    let unsaved = LinkTarget("x.md", document: URL(string: "untitled:1")!, folder: nil)
    #expect(unsaved == .missing)
}

// MARK: - What is done

@MainActor private final class Recorder {
    var done: [String] = []
    var answer = true
    var whileAsking: @MainActor () async -> Void = {}
    lazy var requests = DocumentRequests(files: files, actions: .init(
        openOutside: { [unowned self] in done.append("outside \($0.absoluteString)") },
        openTab: { [unowned self] in done.append("tab \($0.lastPathComponent) \($1 ?? "-")") },
        openInItsProgram: { [unowned self] in done.append("program \($0.lastPathComponent)") },
        showInFinder: { [unowned self] in done.append("finder \($0.lastPathComponent)") },
        ask: { [unowned self] in
            done.append("ask \($0.lastPathComponent)")
            await whileAsking()
            return answer
        },
        reportMissing: { [unowned self] in done.append("missing \($0)") }))
    let files = FileSchemeHandler { _ in nil }

    func take() -> [String] { defer { done = [] }; return done }
}

@Test @MainActor func eachLinkDoesOneThing() async throws {
    let disk = try Disk(), recorder = Recorder()
    for name in ["Open/b.md", "Open/a.pdf", "Open/a.zip", "Out/x.md", "Out/x.png", "Out/x.zip"] { _ = try disk.file(name) }
    @MainActor func follow(_ href: String) async -> [String] {
        await recorder.requests.follow(href, document: disk.document, folder: disk.open)
        return recorder.take()
    }
    #expect(await follow("https://example.com/") == ["outside https://example.com/"])
    #expect(await follow("../b.md#c") == ["tab b.md c"])
    #expect(await follow("../a.pdf") == ["program a.pdf"])
    #expect(await follow("../a.zip") == ["finder a.zip"])
    #expect(await follow("..") == ["finder Open"])
    #expect(await follow("none.md") == ["missing none.md"])
    #expect(await follow("javascript:x") == [])
    #expect(await follow("../../Out/x.md#c") == ["ask x.md", "tab x.md c"])
    #expect(await follow("../../Out/x.zip") == ["ask x.zip", "finder x.zip"])
    recorder.answer = false
    #expect(await follow("../../Out/x.md") == ["ask x.md"])
    // A second click while the question is there.
    recorder.whileAsking = {
        recorder.whileAsking = {}
        await recorder.requests.follow("../../Out/x.png", document: disk.document, folder: disk.open)
    }
    #expect(await follow("../../Out/x.md") == ["ask x.md"])
}

@Test @MainActor func aPictureOutsideIsAllowedOnlyAfterAYes() async throws {
    let disk = try Disk(), recorder = Recorder(), path = "../../Out/x.png"
    let picture = try disk.file("Out/x.png")
    recorder.answer = false
    #expect(await !recorder.requests.askAccess(path, document: disk.document, folder: disk.open))
    #expect(await recorder.files.resolve(path, folder: disk.open, document: disk.document) == .ask(picture))
    recorder.answer = true
    #expect(await recorder.requests.askAccess(path, document: disk.document, folder: disk.open))
    #expect(await recorder.files.resolve(path, folder: disk.open, document: disk.document) == .allow(picture))
    #expect(recorder.take() == ["ask x.png", "ask x.png"])
}

// MARK: - The page

@Test func withoutWebMediaThePolicyLetsNoRequestOut() {
    let on = AppSchemeHandler.contentPolicy(loadsWebMedia: true), off = AppSchemeHandler.contentPolicy(loadsWebMedia: false)
    #expect(!off.contains("http") && !off.contains("mid-web"))
    // A picture from the web never comes from there directly: the app looks at it first.
    #expect(on.contains("img-src mid-app: mid-file: data: blob:;") && on.contains("connect-src mid-app: mid-file: mid-web:;"))
    #expect(on.contains("media-src mid-file: https:;"))
    #expect(on.replacingOccurrences(of: " https:", with: "").replacingOccurrences(of: " mid-web:", with: "") == off)
}

@Test @MainActor func theMenuKeepsNoWayOut() {
    let menu = NSMenu()
    func add(_ name: String?) {
        let item = name == "-" ? NSMenuItem.separator() : NSMenuItem(title: name ?? "Suggestion", action: nil, keyEquivalent: "")
        if let name, name != "-" { item.identifier = .init("WKMenuItemIdentifier" + name) }
        menu.addItem(item)
    }
    ["OpenLink", "OpenLinkInNewWindow", "DownloadLinkedFile", "CopyLink", "-", "OpenImageInNewWindow", "DownloadImage", "CopyImage", "-",
     "OpenMediaInNewWindow", "DownloadMedia", "CopyMediaLink", "-", "Reload", "GoBack", "SearchWeb", "SomethingNew", "-", "LookUp", "Copy",
     nil, "-", "ShareMenu"].forEach(add)
    EditorWebView.removeWaysOut(of: menu)
    #expect(menu.items.map { $0.isSeparatorItem ? "-" : $0.identifier?.rawValue.replacingOccurrences(of: "WKMenuItemIdentifier", with: "") ?? "" }
        == ["CopyImage", "-", "LookUp", "Copy", ""])
}
