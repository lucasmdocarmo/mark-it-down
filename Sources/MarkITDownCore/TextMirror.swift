import Foundation

/// The app's own copy of an open file's text, and which version of the editor's text it equals.
/// Saving and recovery read this copy, so it changes only by edits that provably fit.
@MainActor public final class TextMirror {
    public private(set) var buffer: TextBuffer
    public private(set) var version = 0

    public init(_ buffer: TextBuffer) {
        self.buffer = buffer
    }

    /// Takes over the change that led to `version`, after which the text is `length` long.
    /// Throws, with nothing changed, if that is not the next version or the edits don't lead there.
    public func apply(_ edits: [TextEdit], version: Int, length: Int) throws {
        let growth = edits.reduce(0) { $0 + $1.insert.utf16.count - ($1.to - $1.from) }
        guard version == self.version + 1, length == buffer.length + growth else { throw CodecError.invalidEdit }
        try buffer.apply(edits)
        self.version = version
    }

    /// Makes up for missed changes and returns the edit that did it, if one was needed. It is the smallest there
    /// is, because the editor's text doesn't say how the file writes its line ends.
    public func catchUp(to text: String, version: Int) throws -> [TextEdit] {
        let edits = TextEdit.smallest(from: Array(buffer.text.utf16), to: Array(text.utf16))
        if !edits.isEmpty { try buffer.apply(edits) }
        self.version = version
        return edits
    }

    /// For text that didn't come from the editor. While the file is open there, `EditorBridge.reload` does this.
    public func replace(with buffer: TextBuffer, version: Int) {
        self.buffer = buffer
        self.version = version
    }
}

extension TextEdit {
    /// The one edit between the first and the last difference, or none. It never splits a surrogate pair.
    static func smallest(from old: [UInt16], to new: [UInt16]) -> [TextEdit] {
        guard old != new else { return [] }
        let shorter = min(old.count, new.count)
        var start = 0
        while start < shorter, old[start] == new[start] { start += 1 }
        if start > 0, UTF16.isLeadSurrogate(old[start - 1]) { start -= 1 }
        var end = 0
        while end < shorter - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(old[old.count - end]) { end -= 1 }
        let insert = String(decoding: new[start..<new.count - end], as: UTF16.self)
        return [TextEdit(from: start, to: old.count - end, insert: insert)]
    }
}
