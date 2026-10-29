import Clocks
import FileSystemPort
import Foundation
import GeoLookup

// geo-build: converts a DB-IP "IP to City Lite" CSV archive into the compact database and prints its provenance.
//   geo-build --input dbip-city-lite-2026-10.csv.gz --month 2026-10 --output geoip.ocgeo [--source-url URL]
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}
var input: String?
var month: String?
var output: String?
var sourceURL: String?
var arguments = CommandLine.arguments.dropFirst()
while let option = arguments.popFirst() {
    func value() -> String {
        guard let v = arguments.popFirst() else { fail("\(option) needs a value") }
        return v
    }
    switch option {
    case "--input": input = value()
    case "--month": month = value()
    case "--output": output = value()
    case "--source-url": sourceURL = value()
    case "--help", "-h":
        print("geo-build --input <csv.gz> --month YYYY-MM --output <file> [--source-url URL]")
        exit(0)
    default: fail("unknown option \(option)")
    }
}
guard let input, let month, let output else { fail("--input, --month and --output are required") }
guard let url = sourceURL ?? GeoSource.downloadURL(month: month)?.absoluteString else { fail("invalid month") }
do {
    let clock = SystemClock()
    let started = clock.now()
    let metadata = try GeoArchive.buildDatabase(
        fromGzipCSV: URL(fileURLWithPath: input), sourceURL: url, datasetMonth: month, builtAt: started, to: URL(fileURLWithPath: output))
    let database = try GeoDatabase(contentsOf: URL(fileURLWithPath: output))
    let report = try database.validateDeeply()
    let size = try LiveFileSystem().attributes(URL(fileURLWithPath: output)).size
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(metadata), as: UTF8.self))
    print("output bytes: \(size)  output sha256 (content): \(database.contentSHA256)")
    print(
        "validated: \(report.ipv4Ranges) IPv4 ranges, \(report.ipv6Ranges) IPv6 ranges, \(report.places) places (\(report.locatedPlaces) located) "
            + "in \(String(format: "%.1f", clock.now().timeIntervalSince(started))) s"
    )
} catch { fail("failed: \(error)") }
