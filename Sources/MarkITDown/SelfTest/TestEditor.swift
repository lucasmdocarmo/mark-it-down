import AppKit
import MarkITDownCore
import WebKit

/// A window with a page, and input that takes the way of real input without the window ever having the keyboard.
@MainActor final class TestEditor {
    let view: EditorWebView
    let bridge: EditorBridge
    let files: FileSchemeHandler
    let window: NSWindow
    private(set) var messages: [EditorMessage] = []
    private var opened = 0
    private var keysPressed = 0

    /// Without web media, because samples name real sites and no test may ask one for anything.
    init(inWindow: Bool = true, folder: URL? = nil, loadsWebMedia: Bool = false) {
        weak var bridgeOfPage: EditorBridge?
        files = FileSchemeHandler { id in
            bridgeOfPage?.file(withID: id).map { ($0.url, folder) }
        }
        view = EditorWebView(files: files, loadsWebMedia: loadsWebMedia)
        bridge = EditorBridge(webView: view)
        bridgeOfPage = bridge
        window = makeWindow(showing: NSView())
        bridge.onMessage = { [unowned self] in messages.append($0) }
        if inWindow { putInWindow() }
    }

    func putInWindow() {
        window.contentView = view
        window.orderFrontRegardless()
        window.makeFirstResponder(view)
    }

    /// Opens and shows a file made of `content`.
    func open(_ content: String, kind: String = "plain", view state: ViewState = ViewState()) async throws -> (FileID, TextMirror) {
        opened += 1
        let file = FileID(URL(filePath: "/tmp/mid-contents-test/\(opened).txt"))
        let mirror = TextMirror(try TextBuffer(data: Data(content.utf8)))
        try await open(file, mirror, kind: kind, view: state)
        return (file, mirror)
    }

    func open(_ file: FileID, _ mirror: TextMirror, kind: String = "plain", view state: ViewState = ViewState()) async throws {
        try await bridge.open(file, mirror, kind: kind, view: state, base: "")
        let counts = try await page("""
            if (window.keysReleased !== undefined) return 'yes';
            window.keysReleased = 0;
            window.addEventListener('keyup', () => window.keysReleased++, true);
            return 'no';
            """)
        if counts == "no" { keysPressed = 0 }
        try await bridge.show(file)
        messages = []
    }

    func forgetMessages() { messages = [] }

    /// What the system calls when a key press or an input method produces text.
    func type(_ text: String) {
        input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// What an input method calls while its text is unfinished.
    func compose(_ text: String) {
        input.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    var input: any NSTextInputClient { view as Any as! any NSTextInputClient }

    /// Presses a key, handed straight to the view.
    func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        keysPressed += 1
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
        }
    }

    /// A real click, handed straight to the view, on the middle of the first element that `selector` finds.
    func click(_ selector: String) async throws {
        let place = try await middle(of: selector)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = mouse(type, at: place)
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
        try await Task.sleep(for: .milliseconds(50))
    }

    func point(at selector: String) async throws {
        view.mouseMoved(with: mouse(.mouseMoved, at: try await middle(of: selector)))
        try await Task.sleep(for: .milliseconds(50))
    }

    private func mouse(_ type: NSEvent.EventType, at place: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: view.convert(place, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func middle(of selector: String) async throws -> NSPoint {
        let place = try await page("""
            const { left, top, width, height } = document.querySelector(selector).getBoundingClientRect();
            return (left + width / 2) + ' ' + (top + height / 2);
            """, ["selector": selector]).split(separator: " ").compactMap { Double($0) }
        return NSPoint(x: place[0], y: view.isFlipped ? place[1] : view.bounds.height - place[1])
    }

    @discardableResult
    func page(_ script: String, _ arguments: [String: Any] = [:]) async throws -> String {
        let value = try await view.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
        return value as? String ?? String(describing: value)
    }

    func until(_ seconds: Double = 5, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Ends this view's page as a crash would, and nothing else.
    func crashPage() -> Bool {
        guard let process = view.value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 else { return false }
        return kill(process, SIGKILL) == 0
    }

    /// The version once all input so far has arrived.
    func settled(_ file: FileID) async throws -> Int {
        // Input goes to the page's process on its own way, which a call to the page does not wait for. Keys take
        // the longest, because the system's text input has its say first.
        let deadline = ContinuousClock.now + .seconds(10)
        while try await page("return String(window.keysReleased ?? 0)") != "\(keysPressed)" {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        return try await bridge.flush(file)
    }
}

func units(_ text: String) -> [UInt16] { Array(text.utf16) }

/// Pastes `text`.
let pasteScript = """
    const data = new DataTransfer();
    data.setData('text/plain', text);
    document.querySelector('.cm-content').dispatchEvent(
      new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    """
