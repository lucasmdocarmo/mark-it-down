import Foundation

private let newline: UInt16 = 0x0A
private let carriageReturn: UInt16 = 0x0D
/// Large files are held in pieces about this long, so that a key press rewrites one piece, not the file.
private let pieceLength = 32_768

private struct Piece: Sendable {
    /// UTF-16, every line end a single "\n".
    var units: [UInt16] = []
    /// How each "\n" in `units` is written in the file. Empty when the whole file uses one ending.
    var endings: [LineEnding] = []

    func newlines(before index: Int) -> Int {
        units[..<index].reduce(0) { $1 == newline ? $0 + 1 : $0 }
    }

    /// The part in `range`, with the endings that belong to it.
    func slice(_ range: Range<Int>) -> Piece {
        var part = Piece(units: Array(units[range]))
        if !endings.isEmpty {
            let first = newlines(before: range.lowerBound)
            part.endings = Array(endings[first..<first + part.newlines(before: part.units.count)])
        }
        return part
    }
}

/// A file's text for editing, which can be written back without changing a byte that no edit covered.
public struct TextBuffer: Sendable {
    public var encoding: FileEncoding
    public private(set) var isReversible = true

    private var pieces: [Piece] = []
    private var count = 0
    /// The one ending of the file, or nil when it mixes them and each line keeps its own.
    private var uniformEnding: LineEnding?
    /// A UTF-16 file opened as such by choice may have no byte order mark, and must not gain one.
    private(set) var marklessEncoding: FileEncoding?
    /// Windows-1252 was our guess, so what is saved has to lead to the same guess again.
    private(set) var guessedWindows1252 = false
    /// Kept only for a file that cannot be rebuilt from its text.
    private var original: (data: Data, encoding: FileEncoding)?
    private var isEdited = false

    /// A nil `encoding` means detect it.
    public init(data: Data, encoding: FileEncoding? = nil) throws {
        let chosen = encoding
        let encoding = encoding ?? TextCodec.detect(data)
        self.encoding = encoding
        guessedWindows1252 = chosen == nil && encoding == .windows1252
        load(try TextCodec.decode(data, as: encoding))
        if encoding == .utf16LE || encoding == .utf16BE, !data.starts(with: TextCodec.mark(of: encoding)) {
            marklessEncoding = encoding
        }
        if (try? encodedText()) != data {
            isReversible = false
            original = (data, encoding)
        }
    }

    /// The buffer of a lost session, which saves the same bytes as that one would have. It counts as edited.
    public init(recovering record: RecoveryRecord) {
        encoding = record.encoding
        marklessEncoding = record.marklessEncoding
        guessedWindows1252 = record.guessedWindows1252
        isEdited = true
        load(Array(record.text.utf16))
    }

    public var text: String {
        String(decoding: pieces.flatMap(\.units), as: UTF16.self)
    }

    /// In UTF-16 units, each line end counting as one.
    public var length: Int { count }

    /// Whether both hold the same text in the same encoding. Line endings don't count: undoing the deletion of a line
    /// end may bring it back in another style, and it is still the text that was there.
    ///
    /// Quick enough for every key press: pieces no edit has touched since one buffer was copied from the other are the
    /// same memory, which `==` notices.
    public func hasSameContent(as other: TextBuffer) -> Bool {
        guard count == other.count, encoding == other.encoding else { return false }
        var (mine, theirs) = (0, 0), (start, otherStart) = (0, 0)
        while mine < pieces.count, theirs < other.pieces.count {
            let a = pieces[mine].units, b = other.pieces[theirs].units
            if start == 0, otherStart == 0, a.count == b.count {
                guard a == b else { return false }
                (mine, theirs) = (mine + 1, theirs + 1)
                continue
            }
            let length = min(a.count - start, b.count - otherStart)
            guard a[start..<start + length] == b[otherStart..<otherStart + length] else { return false }
            (start, otherStart) = (start + length, otherStart + length)
            if start == a.count { (mine, start) = (mine + 1, 0) }
            if otherStart == b.count { (theirs, otherStart) = (theirs + 1, 0) }
        }
        return true
    }

    /// The text with the line endings the file has, for a copy that must bring back the same file.
    var rawText: String {
        String(decoding: rawUnits, as: UTF16.self)
    }

    /// The file's new content.
    public func encoded() throws -> Data {
        if let original {
            // Re-encoding would silently change bytes, so only the untouched file may come back.
            guard !isEdited, encoding == original.encoding else { throw CodecError.notReversible }
            return original.data
        }
        let data = try encodedText()
        // All ASCII reads the same either way.
        if guessedWindows1252, isEdited, encoding == .windows1252,
           TextCodec.detect(data) != .windows1252, data.contains(where: { $0 >= 0x80 }) {
            throw CodecError.wouldBeReadDifferently
        }
        return data
    }

    /// `edits` are sorted, do not overlap and all count from the text before this call.
    /// If any is unacceptable, none is applied.
    public mutating func apply(_ edits: [TextEdit]) throws {
        var end = 0
        for edit in edits {
            guard edit.from >= end, edit.to >= edit.from, edit.to <= count,
                  !splitsPair(at: edit.from), !splitsPair(at: edit.to),
                  !edit.insert.utf16.contains(carriageReturn)
            else { throw CodecError.invalidEdit }
            end = edit.to
        }
        // Chosen before anything changes, and applied from the last so that earlier offsets stay true.
        let chosen = edits.map { edit in
            uniformEnding == nil && edit.insert.utf16.contains(newline) ? ending(for: edit) : .lf
        }
        for (edit, ending) in zip(edits, chosen).reversed() {
            replace(edit.from..<edit.to, with: Array(edit.insert.utf16), ending: ending)
        }
        // Only the finished text counts: between two edits a CR can meet an LF that will not stay next to it.
        var shift = 0
        for edit in edits {
            let start = edit.from + shift
            separate(at: start)
            separate(at: start + edit.insert.utf16.count)
            shift += edit.insert.utf16.count - (edit.to - edit.from)
        }
        if !edits.isEmpty { isEdited = true }
    }

    // MARK: - Reading

    private mutating func load(_ source: [UInt16]) {
        var piece = Piece()
        var seen: Set<LineEnding> = []
        var index = 0
        while index < source.count {
            var unit = source[index]
            index += 1
            if unit == carriageReturn || unit == newline {
                var ending = LineEnding.lf
                if unit == carriageReturn {
                    let paired = index < source.count && source[index] == newline
                    ending = paired ? .crlf : .cr
                    if paired { index += 1 }
                    unit = newline
                }
                piece.endings.append(ending)
                seen.insert(ending)
            }
            piece.units.append(unit)
            if piece.units.count == pieceLength {
                append(piece)
                piece = Piece()
            }
        }
        if !piece.units.isEmpty || pieces.isEmpty { append(piece) }
        if seen.count < 2 {
            uniformEnding = seen.first ?? .lf
            for i in pieces.indices { pieces[i].endings = [] }
        }
    }

    private mutating func append(_ piece: Piece) {
        pieces.append(piece)
        count += piece.units.count
    }

    // MARK: - Writing

    private func encodedText() throws -> Data {
        try TextCodec.encode(rawUnits, as: encoding, withMark: encoding != marklessEncoding)
    }

    private var rawUnits: [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for piece in pieces {
            if uniformEnding == .lf {
                units += piece.units
                continue
            }
            var next = 0
            for unit in piece.units {
                guard unit == newline else {
                    units.append(unit)
                    continue
                }
                switch uniformEnding ?? piece.endings[next] {
                case .lf: units.append(newline)
                case .cr: units.append(carriageReturn)
                case .crlf: units += [carriageReturn, newline]
                }
                next += 1
            }
        }
        return units
    }

    // MARK: - Editing

    /// The piece holding offset `position` and the offset inside it. A boundary belongs to the earlier piece.
    private func locate(_ position: Int) -> (piece: Int, offset: Int) {
        var offset = position
        for (index, piece) in pieces.enumerated() {
            if offset <= piece.units.count { return (index, offset) }
            offset -= piece.units.count
        }
        preconditionFailure("offset outside the text")
    }

    private func unit(at position: Int) -> UInt16 {
        let (piece, offset) = locate(position + 1)
        return pieces[piece].units[offset - 1]
    }

    private func splitsPair(at position: Int) -> Bool {
        position > 0 && position < count
            && UTF16.isLeadSurrogate(unit(at: position - 1)) && UTF16.isTrailSurrogate(unit(at: position))
    }

    /// The ending of the newline before the edit, else of the one after it, else LF.
    private func ending(for edit: TextEdit) -> LineEnding {
        let (first, start) = locate(edit.from)
        let earlier = pieces[first].newlines(before: start)
        if earlier > 0 { return pieces[first].endings[earlier - 1] }
        if let ending = pieces[..<first].last(where: { !$0.endings.isEmpty })?.endings.last { return ending }

        let (last, stop) = locate(edit.to)
        let skipped = pieces[last].newlines(before: stop)
        if skipped < pieces[last].endings.count { return pieces[last].endings[skipped] }
        return pieces[(last + 1)...].first(where: { !$0.endings.isEmpty })?.endings.first ?? .lf
    }

    private mutating func replace(_ range: Range<Int>, with insert: [UInt16], ending: LineEnding) {
        let (index, start) = locate(range.lowerBound)
        let (last, stop) = locate(range.upperBound)
        var end = stop
        if last != index {
            var joined = pieces[index].slice(0..<start)
            let tail = pieces[last].slice(stop..<pieces[last].units.count)
            joined.units += tail.units
            joined.endings += tail.endings
            pieces.replaceSubrange(index...last, with: [joined])
            end = start
        }
        if uniformEnding == nil {
            let first = pieces[index].newlines(before: start)
            let removed = pieces[index].units[start..<end].count { $0 == newline }
            let added = insert.count { $0 == newline }
            pieces[index].endings.replaceSubrange(first..<first + removed, with: repeatElement(ending, count: added))
        }
        pieces[index].units.replaceSubrange(start..<end, with: insert)
        count += insert.count - range.count

        let length = pieces[index].units.count
        if length > 2 * pieceLength {
            let whole = pieces[index]
            pieces.replaceSubrange(index...index, with: stride(from: 0, to: length, by: pieceLength).map {
                whole.slice($0..<min($0 + pieceLength, length))
            })
        } else if length == 0, pieces.count > 1 {
            pieces.remove(at: index)
        }
    }

    /// A CR ending right before an LF ending would be read back as one CRLF, losing a line.
    /// The first becomes CRLF, which keeps both and cannot fuse with anything further on.
    private mutating func separate(at position: Int) {
        guard uniformEnding == nil, position > 0, position < count,
              unit(at: position - 1) == newline, unit(at: position) == newline
        else { return }
        let (first, before) = locate(position)
        let (second, after) = locate(position + 1)
        let earlier = pieces[first].newlines(before: before - 1)
        let later = pieces[second].newlines(before: after - 1)
        if pieces[first].endings[earlier] == .cr, pieces[second].endings[later] == .lf {
            pieces[first].endings[earlier] = .crlf
        }
    }
}
