import Foundation
import Testing
@testable import MarkITDownCore

private let mixed = "one\r\ntwo\n😀\rfour\r\n"

@MainActor private func mirror(_ file: String) throws -> TextMirror {
    TextMirror(try TextBuffer(data: Data(file.utf8)))
}

@MainActor @Test func aCheckedChangeRaisesTheVersion() throws {
    let mirror = try mirror("a\r\nb")
    try mirror.apply([TextEdit(from: 3, to: 3, insert: "👋")], version: 1, length: 5)
    #expect(mirror.version == 1)
    #expect(try mirror.buffer.encoded() == Data("a\r\nb👋".utf8))
}

@MainActor @Test(arguments: [
    (edits: [TextEdit(from: 0, to: 0, insert: "x")], version: 2, length: 17),  // one was missed
    (edits: [TextEdit(from: 0, to: 0, insert: "x")], version: 0, length: 17),
    (edits: [TextEdit(from: 0, to: 0, insert: "x")], version: 1, length: 16),
    (edits: [TextEdit(from: 9, to: 9, insert: "x")], version: 1, length: 17),  // inside the emoji
])
func aChangeThatDoesNotFitIsRefusedWhole(edits: [TextEdit], version: Int, length: Int) throws {
    let mirror = try mirror(mixed)
    #expect(mirror.buffer.length == 16)
    #expect(throws: CodecError.invalidEdit) { try mirror.apply(edits, version: version, length: length) }
    #expect(mirror.version == 0)
    #expect(try mirror.buffer.encoded() == Data(mixed.utf8))
}

@MainActor @Test func catchingUpChangesOnlyWhatDiffers() throws {
    let mirror = try mirror(mixed)
    let edits = try mirror.catchUp(to: "one\ntwo\n😁\nfour\n", version: 7)
    // The emoji share their first half, and an edit covers whole characters.
    #expect(edits == [TextEdit(from: 8, to: 10, insert: "😁")])
    #expect(mirror.version == 7)
    #expect(try mirror.buffer.encoded() == Data("one\r\ntwo\n😁\rfour\r\n".utf8))
}

@MainActor @Test(arguments: [
    ("", "abc"), ("abc", ""), ("aaa", "aa"), ("aa", "aaa"), ("a😀", "a😀😀"), ("😀😁", "😁"), ("🈁x", "😁x"), ("e\u{301}", "\u{E9}"),
])
func catchingUpReachesTheTextFromAnywhere(old: String, new: String) throws {
    let mirror = try mirror(old)
    _ = try mirror.catchUp(to: new, version: 1)
    #expect(Array(mirror.buffer.text.utf16) == Array(new.utf16))
}

@MainActor @Test func catchingUpWithTheSameTextIsNoEdit() throws {
    let mirror = try mirror(mixed)
    #expect(try mirror.catchUp(to: mirror.buffer.text, version: 3).isEmpty)
    #expect(mirror.version == 3)
    #expect(try mirror.buffer.encoded() == Data(mixed.utf8))
}

@MainActor @Test func replacingTakesTheNewFilesLineEndings() throws {
    let mirror = try mirror("a\nb\n")
    mirror.replace(with: try TextBuffer(data: Data("a\r\nb\r\n".utf8)), version: 4)
    #expect(mirror.version == 4)
    #expect(try mirror.buffer.encoded() == Data("a\r\nb\r\n".utf8))
}
