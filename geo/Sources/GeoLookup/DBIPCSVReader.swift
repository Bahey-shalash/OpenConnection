import Foundation

/// One row of the DB-IP "IP to City Lite" CSV (`start,end,continent,country,region,city,latitude,longitude`), split into fields with the
/// addresses and coordinates already parsed. The country and continent codes are not checked here: the place table owns that rule.
struct DBIPRow {
    /// 1-based line number in the CSV, for error messages.
    let line: Int
    let start: GeoAddress.Wide
    let end: GeoAddress.Wide
    let continent: ArraySlice<UInt8>
    let country: ArraySlice<UInt8>
    let region: ArraySlice<UInt8>
    let city: ArraySlice<UInt8>
    /// Micro-degrees; nil when either field is not a number in range.
    let coordinates: (latitude: Int32, longitude: Int32)?
}

/// Frames bytes of any chunking into lines and turns each line into a `DBIPRow`. It knows only the DB-IP column layout: it keeps no
/// tables and no ranges, so it needs no database to be tested. The CSV may use quoted fields with doubled quotes.
struct DBIPCSVReader {
    private var line: [UInt8] = []
    /// Lines consumed so far, empty ones included.
    private(set) var lineCount = 0
    /// Largest accepted line; DB-IP's are under 200 bytes.
    private static let maximumLine = 4096
    private static let fieldCount = 8

    /// Hands every complete line in `chunk` to `row`. A partial last line waits for the next chunk or for `finish`.
    mutating func append(_ chunk: UnsafeRawBufferPointer, row: (DBIPRow) throws -> Void) throws {
        for byte in chunk {
            if byte == 10 {
                try consume(row)
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
                if line.count > Self.maximumLine { throw GeoError.invalidInput("line \(lineCount + 1) is too long") }
            }
        }
    }

    /// Reads a last line that has no newline.
    mutating func finish(row: (DBIPRow) throws -> Void) throws {
        if !line.isEmpty {
            try consume(row)
            line.removeAll()
        }
    }

    private mutating func consume(_ row: (DBIPRow) throws -> Void) throws {
        lineCount += 1
        if line.last == 13 { line.removeLast() }
        if line.isEmpty { return }
        let fields = try Self.split(line, lineCount)
        guard fields.count == Self.fieldCount else { throw GeoError.invalidInput("line \(lineCount): expected 8 fields") }
        guard let start = GeoAddress.parseBytes(fields[0]), let end = GeoAddress.parseBytes(fields[1]) else {
            throw GeoError.invalidInput("line \(lineCount): bad address")
        }
        let latitude = Self.parseCoordinate(fields[6], limit: 90)
        let longitude = Self.parseCoordinate(fields[7], limit: 180)
        try row(
            DBIPRow(
                line: lineCount, start: start, end: end, continent: fields[2], country: fields[3], region: fields[4], city: fields[5],
                coordinates: latitude.flatMap { latitude in longitude.map { (latitude, $0) } }))
    }

    /// Decimal degrees to micro-degrees, rounded; rejects non-numbers and out-of-range values.
    static func parseCoordinate(_ text: ArraySlice<UInt8>, limit: Int32) -> Int32? {
        var index = text.startIndex
        guard index < text.endIndex else { return nil }
        var negative = false
        if text[index] == 45 {
            negative = true
            index += 1
        } else if text[index] == 43 {
            index += 1
        }
        var whole: Int64 = 0
        var digits = 0
        while index < text.endIndex, (48...57).contains(text[index]) {
            whole = whole * 10 + Int64(text[index] - 48)
            index += 1
            digits += 1
            if whole > 1000 { return nil }
        }
        var fraction: Int64 = 0
        var scale = 0
        if index < text.endIndex, text[index] == 46 {
            index += 1
            var roundUp = false
            while index < text.endIndex, (48...57).contains(text[index]) {
                if scale < 6 {
                    fraction = fraction * 10 + Int64(text[index] - 48)
                    scale += 1
                } else if scale == 6 {
                    roundUp = text[index] >= 53
                    scale += 1
                }
                index += 1
                digits += 1
            }
            if roundUp { fraction += 1 }
            while scale < 6 {
                fraction *= 10
                scale += 1
            }
        }
        guard index == text.endIndex, digits > 0 else { return nil }
        let micro = whole * 1_000_000 + fraction
        guard micro <= Int64(limit) * 1_000_000 else { return nil }
        return Int32(negative ? -micro : micro)
    }

    /// CSV record to fields. Handles quoted fields and `""` inside them.
    static func split(_ line: [UInt8], _ number: Int) throws -> [ArraySlice<UInt8>] {
        var fields: [ArraySlice<UInt8>] = []
        var current: [UInt8] = []
        var quoted = false
        var fieldStarted = false
        var i = 0
        while i < line.count {
            let byte = line[i]
            if quoted {
                if byte == 34 {
                    if i + 1 < line.count, line[i + 1] == 34 {
                        current.append(34)
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    current.append(byte)
                }
            } else if byte == 34, !fieldStarted || current.isEmpty {
                quoted = true
                fieldStarted = true
            } else if byte == 44 {
                fields.append(current[...])
                current = []
                fieldStarted = false
            } else {
                current.append(byte)
                fieldStarted = true
            }
            i += 1
        }
        guard !quoted else { throw GeoError.invalidInput("line \(number): unterminated quote") }
        fields.append(current[...])
        return fields
    }
}
