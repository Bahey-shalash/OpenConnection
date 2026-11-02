import Foundation
import GeoLookup

@testable import DaemonHost

/// Fixed inputs and builders for the suites of the geolocation provider, downloader and scheduler and the host's geolocation flow.
enum GeoFixture {
    static let csv = """
        0.0.0.0,0.255.255.255,ZZ,ZZ,,,0,0
        198.51.100.0,198.51.100.255,EU,CH,Zurich,Zurich,47.3769,8.5417
        203.0.113.0,203.0.113.255,AS,JP,Tokyo,Tokyo,35.6895,139.692
        ::,1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,ZZ,ZZ,,,0,0
        2001:db8::,2001:db8:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,50.1109,8.68213

        """
    static func metadata(_ month: String = "2027-01") -> GeoMetadata {
        GeoMetadata(
            sourceURL: "https://download.db-ip.com/free/dbip-city-lite-\(month).csv.gz", sourceFileName: "x.csv.gz",
            sourceSHA256: String(repeating: "cd", count: 32), datasetMonth: month)
    }
    static func database(city: String = "Zurich", month: String = "2027-01") throws -> Data {
        let builder = GeoDatabaseBuilder(metadata: metadata(month))
        try builder.append(Data(csv.replacingOccurrences(of: "Zurich,Zurich", with: "Zurich,\(city)").utf8))
        return try builder.finish().file
    }
    static func gzip(_ text: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "-n"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let writer = input.fileHandleForWriting
        DispatchQueue.global().async {
            writer.write(Data(text.utf8))
            try? writer.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }
    /// Update floors low enough for the five-range fixture.
    static func lowFloors() -> GeoUpdatePolicy {
        var p = GeoUpdatePolicy()
        p.minimumIPv4Ranges = 3
        p.minimumIPv6Ranges = 2
        return p
    }
}

/// Serves archives by dataset month and records the URLs asked for.
final class FakeDownloader: GeoDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var served: [String: Data] = [:]
    private(set) var requested: [URL] = []
    func serve(_ month: String, _ data: Data) { lock.withLock { served[month] = data } }
    func download(_ url: URL, to destination: URL, maximumBytes: Int64) async throws {
        let data = lock.withLock { () -> Data? in
            requested.append(url)
            return served[String(url.lastPathComponent.dropFirst("dbip-city-lite-".count).prefix(7))]
        }
        guard let data else { throw GeoError.notFound }
        try data.write(to: destination)
    }
}
