import AppKit
import WebKit

/// What the page's view does for its window.
extension EditorWebView {
    /// Beside the text. The page can't tell it from its own width, as a docked sidebar is taken off that.
    func setMargin(_ margin: CGFloat) {
        let script = "document.documentElement.style.setProperty('--margin', margin + 'px')"
        callAsyncJavaScript(script, arguments: ["margin": Double(margin)], in: nil, in: .page)
    }

    private var controller: WindowController? { window?.windowController as? WindowController }

    // The page keeps the undo history itself. Text fields have their own, which these don't reach.
    @objc func undo(_ sender: Any?) { run("undo") }
    @objc func redo(_ sender: Any?) { run("redo") }

    private func run(_ command: String) {
        guard let controller, controller.canType else { return }
        Task { try? await controller.bridge.command(command) }
    }

    /// WebKit has no public way to end a page that hangs, and loading it anew would wait for it.
    func endProcess() {
        guard responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let process = value(forKey: "_webProcessIdentifier") as? pid_t, process > 0 else { return }
        kill(process, SIGKILL)
    }

    /// Nil for what WebKit decides.
    func mayDo(_ action: Selector?) -> Bool? {
        guard action == #selector(undo) || action == #selector(redo) else { return nil }
        return controller?.canType ?? false
    }
}
