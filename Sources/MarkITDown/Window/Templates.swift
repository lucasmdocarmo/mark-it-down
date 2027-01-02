import AppKit
import MarkITDownCore

extension AppController {
    /// Makes a project from one of the templates that come with the app, in the folder that `window` has open, or where
    /// the owner says if there is no window. Asks again until it works or the owner gives up.
    func newFromTemplate(_ kind: String, in window: UUID?) {
        let controller = window.flatMap { windows[$0] }
        let sheetOwner = controller?.window ?? start?.window
        guard !isMakingProject, sheetOwner?.attachedSheet == nil,
              let template = Bundle.main.resourceURL?.appending(path: "Templates/\(kind)", directoryHint: .isDirectory)
        else { return }
        isMakingProject = true
        Task {
            defer { isMakingProject = false }
            var name = kind, problem: String?
            while true {
                let parent: URL
                if let open = controller?.currentFolder {
                    guard let typed = await outside.nameProject(open.url, kind, name, problem, sheetOwner) else { return }
                    (parent, name) = (open.url, typed.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    guard let place = await outside.chooseProject(name, sheetOwner) else { return }
                    (parent, name) = (place.deletingLastPathComponent(), place.lastPathComponent)
                }
                do {
                    let (folder, into) = (parent, name)
                    let main = FileID(try await offMain { try FileOperations.newProject(in: folder, named: into, from: template) })
                    show(main, from: window)
                    return
                } catch {
                    problem = error.localizedDescription
                    // The save panel has no room for it.
                    if controller?.currentFolder == nil { outside.tell(error.localizedDescription, sheetOwner) }
                }
            }
        }
    }

    private func show(_ main: FileID, from window: UUID?) {
        if let window, let controller = windows[window] {
            controller.tree.refresh(FileID(main.url.deletingLastPathComponent().deletingLastPathComponent()))
            controller.picked = main
            open(main, permanent: true, in: window)
        } else if window == nil {
            let new = newWindow(folder: FileID(main.url.deletingLastPathComponent()), frame: start?.window?.frame)
            closeStart()
            open(main, permanent: true, in: new)
        }
    }
}
