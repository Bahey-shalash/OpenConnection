import Foundation

/// TCP DNS framing (RFC 1035 section 4.2.2): two-byte length prefixes over a byte stream that may
/// split or coalesce messages arbitrarily.
struct DNSStreamFrameBuffer {
    enum FrameError: Error, Equatable { case invalidLength }
    private var storage: [UInt8] = []
    mutating func append(_ data: Data) throws -> [Data] {
        storage.append(contentsOf: data)
        var frames: [Data] = []
        var offset = 0
        while storage.count - offset >= 2 {
            let length = Int(storage[offset]) << 8 | Int(storage[offset + 1])
            // A message shorter than a DNS header can never be valid; the stream cannot be resynchronised.
            guard length >= 12 else {
                storage.removeAll()
                throw FrameError.invalidLength
            }
            guard storage.count - offset - 2 >= length else { break }
            frames.append(Data(storage[(offset + 2)..<(offset + 2 + length)]))
            offset += 2 + length
        }
        storage.removeFirst(offset)
        return frames
    }
    var bufferedByteCount: Int { storage.count }
    static func encode(_ message: Data) -> Data? {
        guard message.count >= 12, message.count <= 65_535 else { return nil }
        return Data([UInt8(message.count >> 8), UInt8(message.count & 255)]) + message
    }
}
