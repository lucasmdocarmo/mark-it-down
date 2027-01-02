import Foundation
import Testing
@testable import MarkITDownCore

// The numbers are what `synctex view` and `synctex edit` of TeX Live 2026 say for the fixtures.
private func synced(_ name: String = "sync.synctex") throws -> SyncTeX { try #require(SyncTeX(try texFixture(name))) }

private func near(_ place: SyncTeX.Place, _ page: Int, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Bool {
    place.page == page && abs(place.rect.minX - x) < 2 && abs(place.rect.minY - y) < 2
        && abs(place.rect.width - width) < 2 && abs(place.rect.height - height) < 2
}

/// The place `synctex view` names: left, bottom and height of a line's box.
private func leads(_ sync: SyncTeX, _ path: String, _ line: Int, page: Int, bottom: Double, height: Double) -> Bool {
    sync.places(path: path, line: line).contains { near($0, page, 133.768, bottom - height, 343.711, height) }
}

@Test func aLineLeadsToItsPlace() throws {
    let sync = try synced()
    #expect(leads(sync, "sync.tex", 3, page: 0, bottom: 137.554, height: 12.752))
    #expect(leads(sync, "./sync.tex", 4, page: 0, bottom: 158.523, height: 8.856))
    #expect(leads(sync, "/Users/me/work/sync.tex", 5, page: 0, bottom: 158.523, height: 8.856))
    #expect(leads(sync, "sync.tex", 5, page: 0, bottom: 170.478, height: 8.856))
    #expect(leads(sync, "/Users/me/work/./sync.tex", 10, page: 0, bottom: 194.388, height: 8.856))
    #expect(leads(sync, "sync.tex", 15, page: 1, bottom: 136.702, height: 8.856))
    // A list item has boxes within its line; the place is the whole line, once.
    // For a list item `synctex view` gives the column's width; the box TeX made starts after the indent.
    let item = sync.places(path: "sync.tex", line: 18)
    #expect(item.count == 1 && item.allSatisfy { near($0, 1, 158.668, 149.874, 318.805, 6.808) })
    #expect(sync.places(path: "nothing.tex", line: 3).isEmpty && sync.places(path: "", line: 3).isEmpty)
}

@Test func xeTeXPlacesCountTheInchItLeavesOut() throws {
    let sync = try synced("xsync.synctex")
    #expect(leads(sync, "xsync.tex", 3, page: 0, bottom: 137.648, height: 12.725))
    #expect(sync.source(page: 0, at: CGPoint(x: 200, y: 192))?.line == 10)
}

@Test func aPlaceLeadsToItsLine() throws {
    let sync = try synced()
    let clicks: [(Int, Double, Double, String, Int)] = [
        (0, 150, 135, "sync.tex", 3), (0, 300, 157, "sync.tex", 4), (0, 440, 169, "sync.tex", 5),
        (0, 250, 180, "sync.tex", 6), (0, 200, 192, "sync.tex", 10), (0, 170, 216, "ch/part.tex", 3),
        (1, 150, 155, "sync.tex", 18),
    ]
    for (page, x, y, file, line) in clicks {
        let found = try #require(sync.source(page: page, at: CGPoint(x: x, y: y)))
        #expect(found.path == "/Users/me/work/" + file, "\(x) \(y)")
        #expect(abs(found.line - line) <= 1, "\(x) \(y) gave \(found.line)")
    }
    #expect(sync.source(page: 7, at: .zero) == nil)
    #expect(sync.source(page: .min, at: CGPoint(x: Double.nan, y: .infinity)) == nil)
}

@Test func aLineInAnIncludedFile() throws {
    let sync = try synced()
    #expect(leads(sync, "ch/part.tex", 3, page: 0, bottom: 218.299, height: 8.856))
    #expect(leads(sync, "part.tex", 3, page: 0, bottom: 218.299, height: 8.856))
    #expect(sync.places(path: "art.tex", line: 3).isEmpty)
}

@Test func aLineWithoutTextTakesTheNearest() throws {
    let sync = try synced()
    // Lines 8 and 9 are a comment and nothing; TeX notes the end of the paragraph above them at line 7.
    #expect(sync.places(path: "sync.tex", line: 8) == sync.places(path: "sync.tex", line: 7))
    #expect(sync.places(path: "sync.tex", line: 9) == sync.places(path: "sync.tex", line: 10))
    #expect(leads(sync, "sync.tex", 9, page: 0, bottom: 194.388, height: 8.856))
    #expect(!sync.places(path: "sync.tex", line: .max).isEmpty)
    #expect(!sync.places(path: "sync.tex", line: .min).isEmpty)
}

@Test func thereAndBack() throws {
    let sync = try synced()
    let lines = [("sync.tex", [3, 4, 5, 6, 10, 15, 18, 19, 21]), ("ch/part.tex", [1, 3])]
    for (file, numbers) in lines {
        for line in numbers {
            let back = sync.places(path: file, line: line).contains { place in
                stride(from: place.rect.minX + 1, to: place.rect.maxX, by: 4).contains { x in
                    guard let found = sync.source(page: place.page, at: CGPoint(x: x, y: place.rect.midY)) else { return false }
                    return found.path.hasSuffix("/" + file) && abs(found.line - line) <= 1
                }
            }
            #expect(back, "\(file):\(line)")
        }
    }
}

@Test func damagedDataIsNil() throws {
    let whole = try texFixture("sync.synctex")
    #expect(SyncTeX(Data()) == nil)
    #expect(SyncTeX(Data("SyncTeX Version:1\n".utf8)) == nil)
    #expect(SyncTeX(Data("SyncTeX Version:1\nContent:\nPostamble:\n".utf8)) == nil)
    #expect(SyncTeX(Data([0x1F, 0x8B, 0x08, 0x00])) == nil)          // compressed
    #expect(SyncTeX(whole.dropFirst()) == nil)
    for length in stride(from: 0, through: whole.count, by: 101) {
        _ = SyncTeX(whole.prefix(length))?.places(path: "sync.tex", line: 4)
    }
    #expect(SyncTeX(whole.prefix(whole.count / 2)) != nil)           // cut short: what is there is used
}

@Test func hugeNumbersDoNotCrash() throws {
    let huge = String(repeating: "9", count: 60)
    let text = """
    SyncTeX Version:1
    Input:\(huge):/a.tex
    Input:1:/a.tex
    Magnification:\(huge)
    Unit:\(huge)
    X Offset:-\(huge)
    Y Offset:\(huge)
    Content:
    {\(huge)
    [1,\(huge):-\(huge),\(huge):\(huge),\(huge),\(huge)
    (1,2:\(huge),=:-\(huge),-\(huge),\(huge)
    x1,\(huge):-\(huge),\(huge)
    )
    ]
    ]
    )
    }\(huge)

    """
    let sync = try #require(SyncTeX(Data(text.utf8)))
    _ = sync.places(path: "a.tex", line: .max)
    _ = sync.places(path: "a.tex", line: .min)
    for page in [0, Int(Int32.max) - 1, .max] { _ = sync.source(page: page, at: CGPoint(x: 1e308, y: -1e308)) }
    // Boxes opened without end cost no stack.
    let deep = "SyncTeX Version:1\nInput:1:a\nContent:\n{1\n" + String(repeating: "(1,1:0,0:1,1,0\n", count: 100_000)
        + "x1,1:0,0\n"
    #expect(SyncTeX(Data(deep.utf8))?.places(path: "a", line: 1).isEmpty == false)
}
