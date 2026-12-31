import Foundation
import Testing
@testable import MarkITDown

private func mode(_ width: CGFloat, dragged: CGFloat = 240, hidden: Bool? = nil, summoned: Bool = false) -> LayoutMode {
    LayoutMode.of(width: width, sidebarWidth: dragged, hiddenByUser: hidden, summoned: summoned)
}

/// From 680 px the owner's choice decides and summoning means nothing; below, only summoning does.
@Test(arguments: [
    (nil, false, .docked(240), .hidden),
    (nil, true, .docked(240), .overlay),
    (false, false, .docked(240), .hidden),
    (false, true, .docked(240), .overlay),
    (true, false, .hidden, .hidden),
    (true, true, .hidden, .overlay),
] as [(Bool?, Bool, LayoutMode.Sidebar, LayoutMode.Sidebar)])
func placesTheSidebar(hidden: Bool?, summoned: Bool, wide: LayoutMode.Sidebar, narrow: LayoutMode.Sidebar) {
    for width: CGFloat in [680, 1200] {
        #expect(mode(width, hidden: hidden, summoned: summoned).sidebar == wide, "\(width)")
    }
    for width: CGFloat in [420, 519, 520, 679, 679.5] {
        #expect(mode(width, hidden: hidden, summoned: summoned).sidebar == narrow, "\(width)")
    }
}

@Test(arguments: [
    (420, 16, false), (519, 16, false), (520, 24, true), (679, 24, true), (680, 48, true), (1200, 48, true),
] as [(CGFloat, CGFloat, Bool)])
func spacesThePage(width: CGFloat, margin: CGFloat, wordCount: Bool) {
    for hidden in [nil, false, true] {
        for summoned in [false, true] {
            let mode = mode(width, hidden: hidden, summoned: summoned)
            #expect(mode.margin == margin)
            #expect(mode.showsWordCount == wordCount)
        }
    }
}

@Test(arguments: [(0, 180), (179, 180), (180, 180), (300, 300), (400, 400), (401, 400), (9000, 400)] as [(CGFloat, CGFloat)])
func keepsADraggedWidthInBounds(dragged: CGFloat, docked: CGFloat) {
    #expect(mode(1200, dragged: dragged).sidebar == .docked(docked))
}

@Test func knowsTheSmallestWindow() {
    #expect(LayoutMode.smallestWindow == CGSize(width: 420, height: 320))
}
