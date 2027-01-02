import Foundation

/// How the window is laid out at a given width.
struct LayoutMode: Equatable {
    enum Sidebar: Equatable {
        /// Beside the page, this wide.
        case docked(CGFloat)
        /// Over the page.
        case overlay
        case hidden
    }

    let sidebar: Sidebar
    /// Beside the text.
    let margin: CGFloat
    let showsWordCount: Bool

    static let dockingWidth: CGFloat = 680
    static let sidebarWidths: ClosedRange<CGFloat> = 180...400
    /// The page of one of several panes.
    static let smallestPane: CGFloat = 240
    static let smallestWindow = CGSize(width: 420, height: 320)
    /// A narrower page shows no text beside its PDF.
    static let sideWidth: CGFloat = 640

    /// Beside a text that has this much room.
    static func margin(room: CGFloat) -> CGFloat { room >= dockingWidth ? 48 : room >= 520 ? 24 : 16 }

    /// Of `total`, which the text and the PDF share. Neither gets narrower than a pane.
    static func textWidth(share: CGFloat, of total: CGFloat) -> CGFloat {
        min(max((share * total).rounded(), smallestPane), max(total - smallestPane, smallestPane))
    }

    /// `hiddenByUser` is the owner's lasting choice for a window that is wide enough; nil when they made none.
    /// `summoned` is whether the sidebar was called up over a window that is too narrow to dock it.
    /// `isSplit`: this is one pane of several, so it is narrower than what the owner would call narrow.
    static func of(width: CGFloat, sidebarWidth: CGFloat, hiddenByUser: Bool?, summoned: Bool,
                   isSplit: Bool = false) -> LayoutMode {
        let docked = min(max(sidebarWidth, sidebarWidths.lowerBound), sidebarWidths.upperBound)
        let canDock = canDock(width: width, sidebarWidth: docked, isSplit: isSplit)
        let sidebar: Sidebar = if canDock {
            hiddenByUser == true ? .hidden : .docked(docked)
        } else {
            summoned ? .overlay : .hidden
        }
        let room = isSplit && sidebar == .docked(docked) ? width - docked : width
        return LayoutMode(sidebar: sidebar, margin: margin(room: room), showsWordCount: room >= (isSplit ? 360 : 520))
    }

    static func canDock(width: CGFloat, sidebarWidth: CGFloat, isSplit: Bool) -> Bool {
        width >= (isSplit ? sidebarWidth + smallestPane : dockingWidth)
    }
}
