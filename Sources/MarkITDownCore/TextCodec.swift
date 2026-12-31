import Foundation

public enum FileEncoding: Hashable, Codable, Sendable {
    case utf8, utf8BOM, utf16LE, utf16BE, windows1252
    /// Any other encoding, by its `NSStringEncoding` value.
    case system(UInt)
}

public enum LineEnding: String, Codable, Sendable { case lf, crlf, cr }

/// One change from the editor. `from` and `to` are UTF-16 offsets into the text before the change.
public struct TextEdit: Codable, Equatable, Sendable {
    public var from: Int
    public var to: Int
    public var insert: String

    public init(from: Int, to: Int, insert: String) {
        self.from = from
        self.to = to
        self.insert = insert
    }
}

public enum CodecError: Error, Equatable {
    case unencodable(Character)
    case undecodable
    /// The file's bytes could not be rebuilt from its text, so nothing but the original may be written.
    case notReversible
    case invalidEdit
    /// The bytes would be detected as another encoding the next time the file is opened.
    case wouldBeReadDifferently
}

/// Bytes to UTF-16 units and back. Line endings pass through untouched.
enum TextCodec {
    private static let utf8Mark: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let utf16LEMark: [UInt8] = [0xFF, 0xFE]
    private static let utf16BEMark: [UInt8] = [0xFE, 0xFF]

    static func detect(_ data: Data) -> FileEncoding {
        if data.starts(with: utf8Mark) { return .utf8BOM }
        if data.starts(with: utf16LEMark) { return .utf16LE }
        if data.starts(with: utf16BEMark) { return .utf16BE }
        return String(validating: data, as: UTF8.self) != nil ? .utf8 : .windows1252
    }

    static func mark(of encoding: FileEncoding) -> [UInt8] {
        switch encoding {
        case .utf8BOM: utf8Mark
        case .utf16LE: utf16LEMark
        case .utf16BE: utf16BEMark
        case .utf8, .windows1252, .system: []
        }
    }

    /// Damaged input decodes with replacement characters; the caller finds that out by encoding it again.
    static func decode(_ data: Data, as encoding: FileEncoding) throws -> [UInt16] {
        let mark = mark(of: encoding)
        let body = data.starts(with: mark) ? data.dropFirst(mark.count) : data
        switch encoding {
        case .utf8, .utf8BOM:
            return Array(String(decoding: body, as: UTF8.self).utf16)
        case .utf16LE, .utf16BE:
            let high = encoding == .utf16BE ? 0 : 1
            let raw = body.withUnsafeBytes { bytes in
                (0..<bytes.count / 2).map { UInt16(bytes[2 * $0 + high]) << 8 | UInt16(bytes[2 * $0 + 1 - high]) }
            }
            // Half a surrogate pair is replaced here, so that the offsets are those of the text the editor gets.
            return Array(String(decoding: raw, as: UTF16.self).utf16)
        case .windows1252:
            return body.map { windows1252[Int($0)] }
        case .system(let value):
            guard let string = String(data: body, encoding: String.Encoding(rawValue: value))
            else { throw CodecError.undecodable }
            return Array(string.utf16)
        }
    }

    static func encode(_ units: [UInt16], as encoding: FileEncoding, withMark: Bool) throws -> Data {
        var data = Data(withMark ? mark(of: encoding) : [])
        switch encoding {
        case .utf8, .utf8BOM:
            data.append(contentsOf: String(decoding: units, as: UTF16.self).utf8)
        case .utf16LE, .utf16BE:
            let bigEndian = encoding == .utf16BE
            var body = bigEndian ? units.map(\.bigEndian) : units.map(\.littleEndian)
            body.withUnsafeMutableBytes { data.append(contentsOf: $0) }
        case .windows1252:
            data.reserveCapacity(units.count)
            for (index, unit) in units.enumerated() {
                if unit < 0x80 || (0xA0...0xFF).contains(unit) {
                    data.append(UInt8(unit))
                } else if let byte = windows1252[0x80..<0xA0].firstIndex(of: unit) {
                    data.append(UInt8(byte))
                } else {
                    let rest = String(decoding: units[index...].prefix(2), as: UTF16.self)
                    throw CodecError.unencodable(Character(rest.unicodeScalars.first!))
                }
            }
        case .system(let value):
            let system = String.Encoding(rawValue: value)
            let string = String(decoding: units, as: UTF16.self)
            // Some encoders write bytes that read back as another character, so each save is read back.
            func bytes(_ text: String) -> Data? {
                guard let body = text.data(using: system), let back = String(data: body, encoding: system),
                      back.utf16.elementsEqual(text.utf16)
                else { return nil }
                return body
            }
            guard let body = bytes(string) else {
                // Halved, not tried one by one: that takes seconds on a large file.
                var part = Substring(string)
                while part.count > 1 {
                    let middle = part.index(part.startIndex, offsetBy: part.count / 2)
                    part = bytes(String(part[..<middle])) == nil ? part[..<middle] : part[middle...]
                }
                guard let character = part.first, bytes(String(part)) == nil else { throw CodecError.notReversible }
                throw CodecError.unencodable(character)
            }
            data.append(body)
        }
        return data
    }

    /// Our own table: Apple's decoder rejects 81, 8D, 8F, 90 and 9D, which here stand for themselves.
    private static let windows1252: [UInt16] = (0..<0x80).map { $0 } + [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    ] + (0xA0...0xFF).map { $0 }
}
