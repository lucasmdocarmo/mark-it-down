import Foundation
import Testing
@testable import MarkITDownCore

/// Sample files that later tests use too.
func fixture(_ name: String) throws -> Data {
    var root = URL(filePath: #filePath)
    for _ in 0..<3 { root.deleteLastPathComponent() } // Tests/MarkITDownCoreTests/this file
    return try Data(contentsOf: root.appending(path: "Fixtures/files/\(name)"))
}

private let sample = "# Title\n\nCafé — “quoted” 漢字 👩‍💻\nlast\n"
private let sampleCRLF = sample.replacingOccurrences(of: "\n", with: "\r\n")

private func utf16Bytes(_ string: String, bigEndian: Bool) -> [UInt8] {
    string.utf16.flatMap { bigEndian ? [UInt8($0 >> 8), UInt8($0 & 0xFF)] : [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
}

private let fixtures: [(name: String, bytes: [UInt8], encoding: FileEncoding)] = [
    ("utf8-lf.md", Array(sample.utf8), .utf8),
    ("utf8-bom-crlf.md", [0xEF, 0xBB, 0xBF] + Array(sampleCRLF.utf8), .utf8BOM),
    ("utf16-le.md", [0xFF, 0xFE] + utf16Bytes(sampleCRLF, bigEndian: false), .utf16LE),
    ("utf16-be.md", [0xFE, 0xFF] + utf16Bytes(sample, bigEndian: true), .utf16BE),
    ("windows-1252-all-bytes.txt", Array(0...255), .windows1252),
    ("cr.md", Array("one\rtwo\r".utf8), .utf8),
    ("mixed-endings.md", Array("a\r\nb\nc\rd".utf8), .utf8),
    ("no-final-newline.md", Array("one\ntwo".utf8), .utf8),
    ("empty.md", [], .utf8),
    ("utf8-bom-only.md", [0xEF, 0xBB, 0xBF], .utf8BOM),
    ("decomposed.md", [0x65, 0xCC, 0x81, 0x0A], .utf8),
]

@Test(arguments: fixtures.indices)
func fixtureHasItsExactBytes(index: Int) throws {
    #expect(try fixture(fixtures[index].name) == Data(fixtures[index].bytes))
}

@Test(arguments: fixtures.indices)
func roundTripIsIdentical(index: Int) throws {
    let data = try fixture(fixtures[index].name)
    let buffer = try TextBuffer(data: data)
    #expect(buffer.encoding == fixtures[index].encoding)
    #expect(buffer.isReversible)
    #expect(try buffer.encoded() == data)
}

@Test func textHasOnlyNewlinesAndNoBOM() throws {
    for name in ["utf8-bom-crlf.md", "utf16-le.md", "utf16-be.md"] {
        let text = try TextBuffer(data: fixture(name)).text
        #expect(Array(text.utf16) == Array(sample.utf16), "\(name)")
    }
    #expect(try Array(TextBuffer(data: fixture("mixed-endings.md")).text.utf16) == Array("a\nb\nc\nd".utf16))
}

@Test func windows1252TableAgreesWithApplesWhereAppleHasOne() throws {
    let undefined: Set<UInt8> = [0x81, 0x8D, 0x8F, 0x90, 0x9D]
    for byte in UInt8.min...UInt8.max where byte != 0x0D {
        let units = Array(try TextBuffer(data: Data([byte]), encoding: .windows1252).text.utf16)
        if undefined.contains(byte) {
            #expect(units == [UInt16(byte)])
        } else {
            let apple = try #require(String(data: Data([byte]), encoding: .windowsCP1252))
            #expect(units == Array(apple.utf16), "byte \(byte)")
        }
    }
}

@Test func unencodable() throws {
    var buffer = try TextBuffer(data: Data([0x63, 0x61, 0x66, 0xE9]))
    #expect(buffer.encoding == .windows1252)
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "漢")])
    #expect(throws: CodecError.unencodable("漢")) { try buffer.encoded() }
    // The app then offers UTF-8.
    buffer.encoding = .utf8
    #expect(try buffer.encoded() == Data("漢café".utf8))
}

@Test func unencodableNamesAWholeCharacterBeyondTheBasicPlane() throws {
    var buffer = try TextBuffer(data: Data([0xE9]))
    try buffer.apply([TextEdit(from: 1, to: 1, insert: "😀")])
    #expect(throws: CodecError.unencodable("😀")) { try buffer.encoded() }
}

@Test(arguments: [
    [0xFF, 0xFE, 0x61, 0x00, 0x62] as [UInt8], // odd byte count
    [0xFF, 0xFE, 0x00, 0xD8, 0x61, 0x00],      // half a surrogate pair
    [0xEF, 0xBB, 0xBF, 0x61, 0xFF],            // not UTF-8 after a UTF-8 BOM
])
func badInputIsNotReversibleAndNeverRewritten(bytes: [UInt8]) throws {
    var buffer = try TextBuffer(data: Data(bytes))
    #expect(!buffer.isReversible)
    #expect(try buffer.encoded() == Data(bytes))
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "x")])
    #expect(throws: CodecError.notReversible) { try buffer.encoded() }
}

@Test func changingTheEncodingOfANonReversibleBufferThrows() throws {
    var buffer = try TextBuffer(data: Data([0xFF, 0xFE, 0x61]))
    buffer.encoding = .utf8
    #expect(throws: CodecError.notReversible) { try buffer.encoded() }
}

private let shiftJIS = FileEncoding.system(
    CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.shiftJIS.rawValue)))

@Test func otherSystemEncodings() throws {
    let data = Data([0x93, 0xFA, 0x96, 0x7B, 0x0D, 0x0A]) // 日本 CRLF
    var buffer = try TextBuffer(data: data, encoding: shiftJIS)
    #expect(Array(buffer.text.utf16) == Array("日本\n".utf16))
    #expect(buffer.isReversible)
    #expect(try buffer.encoded() == data)
    try buffer.apply([TextEdit(from: 3, to: 3, insert: "日")])
    #expect(try buffer.encoded() == data + Data([0x93, 0xFA]))
    try buffer.apply([TextEdit(from: 0, to: 0, insert: "é")])
    #expect(throws: CodecError.unencodable("é")) { try buffer.encoded() }
}

@Test func undecodableSystemEncodingThrows() {
    #expect(throws: CodecError.undecodable) { try TextBuffer(data: Data([0x82]), encoding: shiftJIS) }
}

@Test func explicitEncodingOverridesDetection() throws {
    let utf8 = Data("é".utf8)
    let asLatin = try TextBuffer(data: utf8, encoding: .windows1252)
    #expect(Array(asLatin.text.utf16) == Array("Ã©".utf16))
    #expect(try asLatin.encoded() == utf8)

    let noBOM = Data([0x61, 0x00, 0x0A, 0x00])
    let asUTF16 = try TextBuffer(data: noBOM, encoding: .utf16LE)
    #expect(Array(asUTF16.text.utf16) == Array("a\n".utf16))
    #expect(asUTF16.isReversible)
    #expect(try asUTF16.encoded() == noBOM)
}

// Shift-JIS writes a backslash as bytes that read back as the full-width "＼".
@Test func aCharacterThatWouldReadBackDifferentlyIsUnencodable() throws {
    var buffer = try TextBuffer(data: Data("a".utf8), encoding: shiftJIS)
    try buffer.apply([TextEdit(from: 1, to: 1, insert: "\\")])
    #expect(throws: CodecError.unencodable("\\")) { try buffer.encoded() }
}

@Test func aNewEncodingBringsItsOwnByteOrderMark() throws {
    var buffer = try TextBuffer(data: Data([0x61, 0x00]), encoding: .utf16LE)
    buffer.encoding = .utf8BOM
    #expect(try buffer.encoded() == Data([0xEF, 0xBB, 0xBF, 0x61]))
}

@Test func theFirstUnencodableCharacterIsNamedWhereverItIs() throws {
    let filler = String(repeating: "a日\n", count: 1_000)
    for text in ["é" + filler, filler + "é" + filler + "ü", filler + "é", filler + "e\u{301}" + filler] {
        var buffer = try TextBuffer(data: Data(), encoding: shiftJIS)
        try buffer.apply([TextEdit(from: 0, to: 0, insert: text)])
        let first = try #require(text.first { $0 != "a" && $0 != "日" && $0 != "\n" })
        #expect(throws: CodecError.unencodable(first)) { try buffer.encoded() }
    }
}

/// A file detected as Windows-1252 whose first "é" is replaced by `text`.
private func replacingFirstAccent(in bytes: [UInt8], with text: String,
                                  encoding: FileEncoding? = nil) throws -> TextBuffer {
    var buffer = try TextBuffer(data: Data(bytes), encoding: encoding)
    try buffer.apply([TextEdit(from: 0, to: 1, insert: text)])
    return buffer
}

// "Ã©" in Windows-1252 is the two bytes of a UTF-8 "é", and "ÿþ" is a UTF-16 mark.
@Test(arguments: ["Ã©", "ÿþ", "þÿ", "ï»¿"])
func aSaveThatWouldBeDetectedDifferentlyThrows(text: String) throws {
    var buffer = try replacingFirstAccent(in: [0xE9], with: text)
    #expect(throws: CodecError.wouldBeReadDifferently) { try buffer.encoded() }
    // The app then offers UTF-8.
    buffer.encoding = .utf8
    #expect(try buffer.encoded() == Data(text.utf8))
}

@Test func aSaveThatStaysWindows1252OrIsASCIIGoesThrough() throws {
    let otherAccent = try replacingFirstAccent(in: [0xE9, 0x20, 0xE9], with: "Ã©")
    #expect(try otherAccent.encoded() == Data([0xC3, 0xA9, 0x20, 0xE9]))
    let ascii = try replacingFirstAccent(in: [0xE9, 0x21], with: "e")
    #expect(try ascii.encoded() == Data("e!".utf8))
    let chosen = try replacingFirstAccent(in: [0xE9], with: "Ã©", encoding: .windows1252)
    #expect(try chosen.encoded() == Data([0xC3, 0xA9]))
    let unedited = try TextBuffer(data: Data([0xE9]))
    #expect(try unedited.encoded() == Data([0xE9]))
}
