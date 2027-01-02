import Compression
import Foundation

/// Opens one gzip file, as Tectonic's SyncTeX and the list of its packages come.
public enum Gzip {
    /// Nil for anything but a whole file with the right length and check sum, and for one that holds more than
    /// `limit` bytes.
    public static func inflate(_ data: Data, limit: Int) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8, bytes[3] & 0xe0 == 0 else { return nil }
        let flags = bytes[3], end = bytes.count - 8
        var start = 10
        if flags & 4 != 0 {   // extra field
            guard start + 2 <= end else { return nil }
            start += 2 + Int(bytes[start]) + Int(bytes[start + 1]) << 8
        }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {   // name, comment
            guard start < end, let zero = bytes[start..<end].firstIndex(of: 0) else { return nil }
            start = zero + 1
        }
        if flags & 2 != 0 { start += 2 }   // check sum of the header
        guard start < end, let found = raw(Array(bytes[start..<end]), limit: limit) else { return nil }
        func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) } }
        guard word(end) == crc(found), word(end + 4) == UInt32(truncatingIfNeeded: found.count) else { return nil }
        return Data(found)
    }

    /// The deflate stream that gzip wraps.
    private static func raw(_ source: [UInt8], limit: Int) -> [UInt8]? {
        let size = 1 << 16
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        return source.withUnsafeBufferPointer { source in
            var stream = compression_stream(dst_ptr: buffer, dst_size: size, src_ptr: source.baseAddress!,
                                            src_size: source.count, state: nil)
            guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
            else { return nil }
            defer { compression_stream_destroy(&stream) }
            stream.src_ptr = source.baseAddress!
            stream.src_size = source.count
            var found: [UInt8] = []
            while true {
                stream.dst_ptr = buffer
                stream.dst_size = size
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let made = size - stream.dst_size
                guard status != COMPRESSION_STATUS_ERROR, found.count + made <= limit else { return nil }
                found += UnsafeBufferPointer(start: buffer, count: made)
                if status == COMPRESSION_STATUS_END { return found }
                // Nothing more comes of a file that is cut off.
                if made == 0 { return nil }
            }
        }
    }

    private static let table: [UInt32] = (0..<256).map { number in
        (0..<8).reduce(UInt32(number)) { value, _ in value & 1 == 1 ? 0xedb8_8320 ^ (value >> 1) : value >> 1 }
    }

    private static func crc(_ bytes: [UInt8]) -> UInt32 {
        ~bytes.reduce(~0) { table[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }
}
