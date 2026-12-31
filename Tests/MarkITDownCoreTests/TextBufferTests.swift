import Foundation
import Testing
@testable import MarkITDownCore

private func buffer(_ string: String) throws -> TextBuffer {
    try TextBuffer(data: Data(string.utf8))
}

private func edited(_ string: String, _ edits: TextEdit...) throws -> Data {
    var result = try buffer(string)
    try result.apply(edits)
    return try result.encoded()
}

@Test func mixedEndingsSurviveEdits() throws {
    let mixed = "a\r\nb\nc\rd"
    #expect(try edited(mixed, TextEdit(from: 2, to: 2, insert: "X")) == Data("a\r\nXb\nc\rd".utf8))
    #expect(try edited(mixed, TextEdit(from: 1, to: 2, insert: "")) == Data("ab\nc\rd".utf8))
    #expect(try edited(mixed, TextEdit(from: 3, to: 3, insert: "\n")) == Data("a\r\nb\r\n\nc\rd".utf8))
}

@Test func newNewlinesTakeTheEndingBeforeThenAfterThenLF() throws {
    #expect(try edited("a\rb\r\nc", TextEdit(from: 0, to: 0, insert: "\n")) == Data("\ra\rb\r\nc".utf8))
    #expect(try edited("a\r\nb\nc", TextEdit(from: 5, to: 5, insert: "\n\n")) == Data("a\r\nb\nc\n\n".utf8))
    #expect(try edited("abc", TextEdit(from: 1, to: 1, insert: "\n")) == Data("a\nbc".utf8))
    #expect(try edited("a\r\nb\r\n", TextEdit(from: 0, to: 4, insert: "z\n")) == Data("z\r\n".utf8))
}

// A CR line end that meets an LF line end would otherwise be read back as a single CRLF.
@Test func twoNewlinesNeverFuseIntoOne() throws {
    #expect(try edited("a\rX\nb\r\n", TextEdit(from: 2, to: 3, insert: "")) == Data("a\r\n\nb\r\n".utf8))
    #expect(try edited("a\rb\n", TextEdit(from: 2, to: 3, insert: "")) == Data("a\r\n\n".utf8))
    #expect(try edited("x\ry\n\n", TextEdit(from: 3, to: 3, insert: "\n"), TextEdit(from: 4, to: 4, insert: "q"))
        == Data("x\ry\r\n\nq\n".utf8))
}

@Test(arguments: ["👩‍💻é", "مرحبا بالعالم"])
func offsetsAreUTF16(original: String) throws {
    var units = Array(original.utf16)
    var result = try buffer(original)
    try result.apply([TextEdit(from: 5, to: 5, insert: "!")])
    units.insert(contentsOf: "!".utf16, at: 5)
    #expect(Array(result.text.utf16) == units)
    #expect(try result.encoded() == Data(String(decoding: units, as: UTF16.self).utf8))
}

@Test func severalEditsAllReferToTheOldText() throws {
    #expect(try edited("abcdef", TextEdit(from: 0, to: 1, insert: "AA"), TextEdit(from: 2, to: 4, insert: ""),
                       TextEdit(from: 6, to: 6, insert: "g")) == Data("AAbefg".utf8))
    #expect(try edited("ab", TextEdit(from: 1, to: 1, insert: "1"), TextEdit(from: 1, to: 1, insert: "2"))
        == Data("a12b".utf8))
}

@Test(arguments: [
    [TextEdit(from: 0, to: 99, insert: "")],
    [TextEdit(from: -1, to: 0, insert: "x")],
    [TextEdit(from: 2, to: 1, insert: "x")],
    [TextEdit(from: 0, to: 0, insert: "x"), TextEdit(from: 99, to: 99, insert: "x")],
    [TextEdit(from: 4, to: 4, insert: "x"), TextEdit(from: 0, to: 0, insert: "x")],
    [TextEdit(from: 0, to: 2, insert: "x"), TextEdit(from: 1, to: 3, insert: "x")],
    [TextEdit(from: 0, to: 0, insert: "a\r\n")],
    [TextEdit(from: 3, to: 3, insert: "x")], // inside the surrogate pair
    [TextEdit(from: 2, to: 3, insert: "")],
])
func editOutOfRangeThrows(edits: [TextEdit]) throws {
    var result = try buffer("a\n😀\r\nb")
    #expect(throws: CodecError.invalidEdit) { try result.apply(edits) }
    #expect(try result.encoded() == Data("a\n😀\r\nb".utf8))
}

@Test func editsDecodeFromTheBridgesJSON() throws {
    let edit = try JSONDecoder().decode(TextEdit.self, from: Data(#"{"from":1,"to":2,"insert":"é"}"#.utf8))
    #expect(edit == TextEdit(from: 1, to: 2, insert: "é"))
}

/// A seeded generator, so a failure can be repeated.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// A CR next to an LF that exists only while a call is being applied must change nothing.
@Test func editsInOneCallAreJudgedByTheirResult() throws {
    let expected = Data("a\rX\nc".utf8)
    #expect(try edited("a\rb\nc", TextEdit(from: 2, to: 3, insert: "X")) == expected)
    #expect(try edited("a\rb\nc", TextEdit(from: 2, to: 2, insert: "X"), TextEdit(from: 2, to: 3, insert: "")) == expected)
}

/// The file as the plainest possible code would keep it: every unit, and for a newline how it is written.
private struct Model {
    var units: [(unit: UInt16, ending: String?)] = []
    /// The file's one ending, or nil when it mixes them.
    let uniform: String?

    init(lines: [(String, String)]) {
        let endings = Set(lines.map(\.1))
        uniform = endings.count < 2 ? endings.first ?? "\n" : nil
        for (text, ending) in lines {
            units += text.utf16.map { ($0, nil) }
            units.append((0x0A, ending))
        }
    }

    mutating func apply(_ edits: [TextEdit]) {
        // The ending before the edit, else the one after it, both read before anything changes.
        let chosen = edits.map { edit in
            uniform ?? units[..<edit.from].last { $0.ending != nil }?.ending
                ?? units[edit.to...].first { $0.ending != nil }?.ending ?? "\n"
        }
        for (edit, ending) in zip(edits, chosen).reversed() {
            units.replaceSubrange(edit.from..<edit.to,
                                  with: edit.insert.utf16.map { ($0, $0 == 0x0A ? ending : nil) })
        }
        // In the finished text, a CR right before an LF would be read back as one line end.
        for i in units.indices.dropLast() where units[i].ending == "\r" && units[i + 1].ending == "\n" {
            units[i].ending = "\r\n"
        }
    }

    var text: [UInt16] { units.map(\.unit) }

    var bytes: Data {
        var out: [UInt16] = []
        for (unit, ending) in units {
            if let ending { out += ending.utf16 } else { out.append(unit) }
        }
        return Data(String(decoding: out, as: UTF16.self).utf8)
    }
}

// The buffer keeps its text in pieces, so this also works on text long enough to have several,
// with edits that cross from one into the next.
@Test(arguments: [(seed: 1, lines: 4), (seed: 2, lines: 4), (seed: 3, lines: 8), (seed: 4, lines: 12_000)])
func randomEditsMatchASimpleModel(seed: UInt64, lines: Int) throws {
    var random = SplitMix(state: seed)
    let long = lines > 1_000
    var model = Model(lines: [])
    var result = try buffer("")
    for round in 0..<(long ? 100 : 2_000) {
        // Short files start again often: edits soon wear away their mix of endings.
        if round % (long ? 100 : 5) == 0 {
            model = Model(lines: (0..<lines).map {
                ("line \($0)".suffix(long ? 10 : 1).description, ["\n", "\r\n", "\r"].randomElement(using: &random)!)
            })
            result = try TextBuffer(data: model.bytes)
        }
        var edits: [TextEdit] = []
        var from = Int.random(in: 0...model.units.count, using: &random)
        for _ in 0..<Int.random(in: 1...4, using: &random) {
            let longest = long && round % 10 == 0 ? 100_000 : 3
            let to = min(model.units.count, from + Int.random(in: 0...longest, using: &random))
            var insert = ["", "", "x", "\n", "\n\n", "é\nz"].randomElement(using: &random)!
            if long && round % 17 == 0 { insert = String(repeating: "long\n", count: 20_000) }
            edits.append(TextEdit(from: from, to: to, insert: insert))
            // Half of the time the next edit touches this one.
            from = min(model.units.count, to + (Bool.random(using: &random) ? 0 : Int.random(in: 1...3, using: &random)))
        }
        try result.apply(edits)
        model.apply(edits)
        if !long || round % 10 == 0 {
            try #require(Array(result.text.utf16) == model.text, "round \(round)")
            try #require(try result.encoded() == model.bytes, "saved bytes, round \(round)")
        }
    }
}

// Each line end that no edit touched must be saved as it was, including far from the start.
@Test func editsInALongMixedFileLeaveTheRestAlone() throws {
    let part = "abc\r\ndef\nghi\r"
    let file = String(repeating: part, count: 20_000)
    var result = try buffer(file)
    let middle = 12 * 10_000 // offsets count one unit for each newline: 12 to a part
    try result.apply([TextEdit(from: middle, to: middle + 1, insert: "Z")])
    var expected = Data(file.utf8)
    expected[13 * 10_000] = UInt8(ascii: "Z")
    #expect(try result.encoded() == expected)
}

// MARK: - Recovery

@Test(arguments: ["", "abc", "a\nb\n", "a\r\nb\r\n", "a\rb\r", "a\r\nb\nc\rd", "\r\r\n\n", "e\u{301}\u{E9}\r\n😀"])
func rawTextKeepsTheRealLineEndings(file: String) throws {
    let original = try buffer(file)
    #expect(Array(original.rawText.utf16) == Array(file.utf16))
    let recovered = try TextBuffer(recovering: record(of: original))
    #expect(try recovered.encoded() == Data(file.utf8))
    #expect(Array(recovered.text.utf16) == Array(original.text.utf16))
}

private func record(of buffer: TextBuffer) throws -> RecoveryRecord {
    try RecoveryRecord(url: URL(filePath: "/x/a.md"), buffer: buffer, stamp: nil, date: Date())
}

@Test func aRecoveredBufferCanBeEditedFurther() throws {
    let file = Data([0xFF, 0xFE]) + "a\r\nb\rc".data(using: .utf16LittleEndian)!
    var recovered = try TextBuffer(recovering: record(of: TextBuffer(data: file)))
    try recovered.apply([TextEdit(from: 3, to: 3, insert: "\n")])
    #expect(try recovered.encoded() == Data([0xFF, 0xFE]) + "a\r\nb\r\n\rc".data(using: .utf16LittleEndian)!)
}

@Test func sameContentIsFoundWhateverTheEditsInBetween() throws {
    let original = try TextBuffer(data: Data(String(repeating: "0123456789\r\n", count: 10_000).utf8))
    var edited = original
    #expect(edited.hasSameContent(as: original))
    try edited.apply([TextEdit(from: 5, to: 6, insert: "x")])
    #expect(!edited.hasSameContent(as: original))
    try edited.apply([TextEdit(from: 5, to: 6, insert: "5")])
    #expect(edited.hasSameContent(as: original))

    // Takes away several pieces and brings them back cut in other places.
    let part = String(decoding: Array(original.text.utf16)[20_000..<90_000], as: UTF16.self)
    try edited.apply([TextEdit(from: 20_000, to: 90_000, insert: "")])
    try edited.apply([TextEdit(from: 20_000, to: 20_000, insert: part)])
    #expect(edited.hasSameContent(as: original))
    #expect(original.hasSameContent(as: edited))
    try edited.apply([TextEdit(from: 95_000, to: 95_001, insert: "!")])
    #expect(!edited.hasSameContent(as: original))

    var converted = original
    converted.encoding = .utf16LE
    #expect(!converted.hasSameContent(as: original))
}
