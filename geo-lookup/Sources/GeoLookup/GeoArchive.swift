import CryptoKit
import FileSystemPort
import Foundation

/// Hashing and building from a downloaded archive: the SHA-256 of the file and the compact database made from its gzip-compressed CSV.
public enum GeoArchive {
    /// SHA-256 (hex) of a file, streamed.
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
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
            try Task.checkCancellation()
            try chunk.withUnsafeBytes { raw in try decoder.process(raw) { text in try builder.append(text) } }
        }
        try decoder.finish()
        return try builder.finish(writingTo: output, fileSystem: fileSystem)
    }
}
