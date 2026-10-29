import Compression
import CryptoKit
import FileSystemPort
import Foundation

/// Incremental gzip (RFC 1952) reader on top of the system's raw-deflate decoder. Memory use is bounded by the chunk size, not by
/// the file: the DB-IP city archive is 82 MB compressed and 690 MB as text. The CRC-32 and size in the trailer are checked.
public final class GzipStreamDecoder {
    private enum State { case header, body, trailer, done }
    private var state = State.header
    private var buffer: [UInt8] = []
    private var stream = compression_stream(
        dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0, src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
    private var started = false
    private var crc: UInt32 = 0xFFFF_FFFF
    private var produced: UInt64 = 0
    private let output: UnsafeMutablePointer<UInt8>
    private static let outputSize = 1 << 20

    public init() { output = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.outputSize) }
    deinit {
        if started { compression_stream_destroy(&stream) }
        output.deallocate()
    }

    /// Feeds compressed bytes; `emit` receives the decompressed bytes in order.
    public func process(_ chunk: UnsafeRawBufferPointer, emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        buffer.append(contentsOf: chunk)
        while true {
            switch state {
            case .done:
                if !buffer.isEmpty { throw GeoError.invalidArchive("data after the end of the gzip stream") }
                return
            case .header:
                guard let consumed = try Self.headerLength(buffer) else { return }
                buffer.removeFirst(consumed)
                guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                    throw GeoError.invalidArchive("decoder unavailable")
                }
                started = true
                state = .body
                crc = 0xFFFF_FFFF
                produced = 0
            case .body:
                // The last 8 bytes are held back: they are the trailer, and the system decoder may swallow input past the end of the deflate data.
                let feedable = buffer.count - 8
                if feedable <= 0 { return }
                let result = try buffer.withUnsafeBufferPointer { source -> (done: Bool, consumed: Int) in
                    stream.src_ptr = source.baseAddress!
                    stream.src_size = feedable
                    var done = false
                    while true {
                        stream.dst_ptr = output
                        stream.dst_size = Self.outputSize
                        let status = compression_stream_process(&stream, 0)
                        let written = Self.outputSize - stream.dst_size
                        if written > 0 {
                            crc = Self.crc32(update: crc, UnsafeBufferPointer(start: output, count: written))
                            produced += UInt64(written)
                            try emit(UnsafeRawBufferPointer(start: output, count: written))
                        }
                        if status == COMPRESSION_STATUS_END {
                            done = true
                            break
                        }
                        if status == COMPRESSION_STATUS_ERROR { throw GeoError.invalidArchive("corrupt deflate data") }
                        // The decoder may hold output back even with room left, so only a call that makes no progress ends the loop.
                        if written == 0 && stream.src_size == 0 { break }
                    }
                    return (done, feedable - stream.src_size)
                }
                buffer.removeFirst(result.consumed)
                if result.done {
                    compression_stream_destroy(&stream)
                    started = false
                    state = .trailer
                } else {
                    return
                }
            case .trailer:
                guard buffer.count >= 8 else { return }
                let expectedCRC = UInt32(buffer[0]) | UInt32(buffer[1]) << 8 | UInt32(buffer[2]) << 16 | UInt32(buffer[3]) << 24
                let expectedSize = UInt32(buffer[4]) | UInt32(buffer[5]) << 8 | UInt32(buffer[6]) << 16 | UInt32(buffer[7]) << 24
                guard expectedCRC == ~crc else { throw GeoError.invalidArchive("CRC-32 mismatch") }
                guard expectedSize == UInt32(truncatingIfNeeded: produced) else { throw GeoError.invalidArchive("size mismatch") }
                buffer.removeFirst(8)
                state = .done
            }
        }
    }

    /// Call after the last chunk. Throws when the stream ended early.
    public func finish() throws { guard state == .done else { throw GeoError.invalidArchive("truncated gzip stream") } }

    /// Length of the gzip header at the start of `bytes`, nil when more bytes are needed.
    static func headerLength(_ bytes: [UInt8]) throws -> Int? {
        guard bytes.count >= 10 else { return nil }
        guard bytes[0] == 0x1f, bytes[1] == 0x8b else { throw GeoError.invalidArchive("not a gzip file") }
        guard bytes[2] == 8 else { throw GeoError.invalidArchive("unsupported compression method") }
        let flags = bytes[3]
        guard flags & 0xE0 == 0 else { throw GeoError.invalidArchive("reserved gzip flags") }
        var position = 10
        if flags & 4 != 0 {
            guard bytes.count >= position + 2 else { return nil }
            let length = Int(bytes[position]) | Int(bytes[position + 1]) << 8
            position += 2 + length
            guard bytes.count >= position else { return nil }
        }
        for flag in [UInt8(8), 16] where flags & flag != 0 {
            guard let zero = bytes[position...].firstIndex(of: 0) else {
                if bytes.count > position + 4096 { throw GeoError.invalidArchive("gzip header too long") }
                return nil
            }
            position = zero + 1
        }
        if flags & 2 != 0 {
            position += 2
            guard bytes.count >= position else { return nil }
        }
        return position
    }

    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 != 0 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }
    static func crc32(update: UInt32, _ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var value = update
        table.withUnsafeBufferPointer { table in
            for byte in bytes { value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
        }
        return value
    }
}

public enum GeoArchive {
    /// SHA-256 (hex) of a file, streamed.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Builds the compact database from a gzip-compressed DB-IP CSV file. The returned metadata has the archive's SHA-256 filled in.
    /// `builtAt` is stamped into the file, so the caller says when (the updater passes its clock's time).
    public static func buildDatabase(
        fromGzipCSV url: URL, sourceURL: String, datasetMonth: String, builtAt: Date, to output: URL, fileSystem: any FileSystem = LiveFileSystem()
    ) throws -> GeoMetadata {
        let hash = try sha256(of: url)
        let metadata = GeoMetadata(
            sourceURL: sourceURL, sourceFileName: GeoSource.fileName(month: datasetMonth), sourceSHA256: hash, datasetMonth: datasetMonth, builtAt: builtAt)
        let builder = GeoDatabaseBuilder(metadata: metadata)
        let decoder = GzipStreamDecoder()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try chunk.withUnsafeBytes { raw in try decoder.process(raw) { text in try builder.append(text) } }
        }
        try decoder.finish()
        return try builder.finish(writingTo: output, fileSystem: fileSystem)
    }
}
