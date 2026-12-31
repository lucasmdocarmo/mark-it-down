import CoreGraphics
import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

@MainActor struct TabLayoutTests {
    @Test func tabsThatFitKeepTheirNaturalWidth() {
        #expect(TabLayout.widths(natural: [120, 150, 100], available: 400) == [120, 150, 100])
        #expect(TabLayout.widths(natural: [120, 150, 100], available: 370) == [120, 150, 100])
        #expect(TabLayout.widths(natural: [], available: 400) == [])
    }

    @Test func noTabIsNarrowerThanTheMinimum() {
        #expect(TabLayout.widths(natural: [40, 120], available: 400) == [96, 120])
        #expect(TabLayout.widths(natural: [40, 40], available: 10) == [96, 96])
    }

    @Test func theWidestGiveWayFirstAndEndEqual() {
        #expect(TabLayout.widths(natural: [200, 100, 180], available: 400) == [150, 100, 150])
        #expect(TabLayout.widths(natural: [200, 200, 200], available: 450) == [150, 150, 150])
        // A pile called setup.md between long names, in a window of 640.
        #expect(TabLayout.widths(natural: [158, 108, 98, 200, 156], available: 536) == [110, 108, 98, 110, 110])
    }

    @Test func theActiveTabKeepsTheWidthItsNameNeeds() {
        #expect(TabLayout.widths(natural: [200, 200, 200], available: 400, active: (1, 150)) == [125, 150, 125])
        // Up to 160, and the others not under the minimum.
        #expect(TabLayout.widths(natural: [200, 200, 200], available: 300, active: (1, 190)) == [96, 160, 96])
        // Its folder shrinks along with the others.
        #expect(TabLayout.widths(natural: [200, 200, 200], available: 480, active: (1, 120)) == [160, 160, 160])
    }

    @Test func theFolderIsShortenedThenHiddenBeforeTheNameIsCut() {
        #expect(TabLayout.texts(name: 60, detail: 40, room: 105) == TabLayout.Texts(name: 60, detail: 40))
        #expect(TabLayout.texts(name: 60, detail: 40, room: 95) == TabLayout.Texts(name: 60, detail: 30))
        #expect(TabLayout.texts(name: 60, detail: 40, room: 80) == TabLayout.Texts(name: 60, detail: nil))
        #expect(TabLayout.texts(name: 60, detail: 40, room: 50) == TabLayout.Texts(name: 50, detail: nil))
    }

    @Test func ofTwoFilesWithOneNameTheFolderAlwaysShows() {
        #expect(TabLayout.texts(name: 60, detail: 40, room: 95, keeping: 28) == TabLayout.Texts(name: 60, detail: 30))
        #expect(TabLayout.texts(name: 60, detail: 40, room: 80, keeping: 28) == TabLayout.Texts(name: 47, detail: 28))
        #expect(TabLayout.texts(name: 60, detail: 20, room: 50, keeping: 28) == TabLayout.Texts(name: 25, detail: 20))
    }

    @Test func shrunkTabsFillTheRoomExactly() {
        let widths = TabLayout.widths(natural: [97, 131, 200, 164, 188], available: 640)
        #expect(abs(widths.reduce(0, +) - 640) < 0.001)
        #expect(widths.allSatisfy { $0 >= 96 })
    }

    @Test func pastTheMinimumTheyOverflow() {
        #expect(TabLayout.widths(natural: [200, 200, 200], available: 250) == [96, 96, 96])
    }

    @Test func scrollsNoFurtherThanItTakesToShowTheActiveTab() {
        // Already in view: nothing moves.
        #expect(TabLayout.scroll(from: 50, showing: 100...196, visible: 300, content: 1000) == 50)
        // Past the right edge, past the left edge.
        #expect(TabLayout.scroll(from: 0, showing: 400...496, visible: 300, content: 1000) == 196)
        #expect(TabLayout.scroll(from: 500, showing: 400...496, visible: 300, content: 1000) == 400)
    }

    @Test func neverScrollsPastTheEnds() {
        #expect(TabLayout.scroll(from: 900, showing: nil, visible: 300, content: 1000) == 700)
        #expect(TabLayout.scroll(from: 80, showing: nil, visible: 300, content: 200) == 0)
        #expect(TabLayout.scroll(from: -20, showing: nil, visible: 300, content: 1000) == 0)
    }

    @Test(arguments: [200.0, 300.0, 611.0]) func everyActiveTabIsFullyVisible(visible: CGFloat) {
        let tabs = (0..<20).map { CGFloat($0) * 100...CGFloat($0) * 100 + 96 }
        for start in stride(from: CGFloat(0), through: 1996 - visible, by: 37) {
            for tab in tabs {
                let offset = TabLayout.scroll(from: start, showing: tab, visible: visible, content: 1996)
                #expect(offset <= tab.lowerBound && tab.upperBound <= offset + visible)
            }
        }
    }

    @Test func aPayloadSurvivesThePasteboardAndRubbishDoesNot() throws {
        let file = FileID(URL(filePath: "/nowhere/a.md"))
        for payload in [TabPayload.item(window: UUID(), UUID()), .file(window: UUID(), file), .file(window: nil, file)] {
            #expect(TabPayload(payload.pasteboardItem.data(forType: TabPayload.type)) == payload)
        }
        #expect(TabPayload(nil) == nil)
        #expect(TabPayload(Data()) == nil)
        #expect(TabPayload(Data("{\"file\":{\"_1\":{\"path\":\"relative\"}}}".utf8)) == nil)
        #expect(TabPayload(Data([0xFF, 0, 0xFE])) == nil)
    }
}
