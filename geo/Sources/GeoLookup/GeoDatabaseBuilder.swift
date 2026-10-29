import FileSystemPort
import Foundation

/// Turns the DB-IP "IP to City Lite" CSV into the compact file. Feed it bytes in any chunking, then `finish`. It coordinates three parts:
/// `DBIPCSVReader` parses the text, `GeoPlaceTable` and the two `GeoRangeEncoder`s collect the data, and `OCGeoWriter` lays out the file.
public final class GeoDatabaseBuilder {
    private var reader = DBIPCSVReader()
    private var ipv4 = GeoRangeEncoder<UInt32>(truncating: false)
    private var ipv6 = GeoRangeEncoder<UInt64>(truncating: true)
    private var places = GeoPlaceTable()
    private var sawIPv6 = false
    private var finished = false
    private let metadata: GeoMetadata

    /// `metadata` carries the source facts; the range and place counts are filled in by `finish`.
    public init(metadata: GeoMetadata) { self.metadata = metadata }

    public func append(_ chunk: Data) throws { try chunk.withUnsafeBytes { try append($0) } }

    public func append(_ chunk: UnsafeRawBufferPointer) throws {
        precondition(!finished, "builder already finished")
        try reader.append(chunk) { try add($0) }
    }

    /// Decimal degrees to micro-degrees (see `DBIPCSVReader`); the tests reach it here.
    static func parseCoordinate(_ text: ArraySlice<UInt8>, limit: Int32) -> Int32? { DBIPCSVReader.parseCoordinate(text, limit: limit) }

    /// Files one row: its place into the tables and its range into the encoder of its address family. IPv4 rows must all come first.
    private func add(_ row: DBIPRow) throws {
        let place = try places.reference(for: row)
        switch (row.start, row.end) {
        case (.v4(let start), .v4(let end)):
            guard !sawIPv6 else { throw GeoError.unsorted(line: row.line) }
            try ipv4.add(start: start, end: end, place: place, line: row.line)
        case (.v6(let start), .v6(let end)):
            if !sawIPv6 {
                ipv4.finish()
                sawIPv6 = true
            }
            try ipv6.add(start: start.high, end: end.high, place: place, line: row.line)
        default: throw GeoError.invalidInput("line \(row.line): mixed address families")
        }
    }

    /// Reads the last line, finishes the encoders and hands the result to the writer. The builder cannot be used afterwards.
    private func close() throws -> OCGeoWriter {
        precondition(!finished, "builder already finished")
        finished = true
        try reader.finish { try add($0) }
        guard reader.lineCount > 0 else { throw GeoError.invalidInput("no rows") }
        if !sawIPv6 { ipv4.finish() }
        ipv6.finish()
        return OCGeoWriter(places: places, ipv4: ipv4, ipv6: ipv6, metadata: metadata)
    }

    /// Finishes the encoders and returns the complete file.
    public func finish() throws -> (file: Data, metadata: GeoMetadata) { try close().file() }

    /// Finishes the encoders and writes the complete file to `url` without assembling it in memory (see `OCGeoWriter.write`).
    public func finish(writingTo url: URL, fileSystem: any FileSystem = LiveFileSystem()) throws -> GeoMetadata {
        try close().write(to: url, fileSystem: fileSystem)
    }
}
