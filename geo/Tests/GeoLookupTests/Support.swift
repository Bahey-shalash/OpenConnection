import XCTest
import Foundation
@testable import GeoLookup

enum Fixture {
    static let small = """
        0.0.0.0,0.255.255.255,ZZ,ZZ,,,0,0
        1.0.0.0,1.0.0.255,OC,AU,Queensland,"South Brisbane",-27.4767,153.017
        1.0.1.0,1.0.3.255,AS,CN,Fujian,Wenquan,26.0998,119.297
        8.8.8.0,8.8.8.255,NA,US,California,"Mountain View",37.386,-122.0838
        9.0.0.0,9.0.0.255,EU,CH,Fribourg,"Quote ""Q"", Comma",46.9219,7.16595
        10.0.0.0,10.0.0.255,NA,US,,,0,0
        255.255.255.0,255.255.255.255,ZZ,ZZ,,,0,0
        ::,1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,ZZ,ZZ,,,0,0
        2001:db8::,2001:db8:ffff:ffff:ffff:ffff:ffff:ffff,EU,DE,Hesse,Frankfurt,50.1109,8.68213
        2001:db9::,2001:db9:0:ffff:ffff:ffff:ffff:ffff,AS,JP,Tokyo,Tokyo,35.6895,139.692
        2001:db9:1::,2001:db9:1:5:7fff:ffff:ffff:ffff,AS,JP,Tokyo,Shibuya,35.659,139.7
        2001:db9:1:5:8000::,2001:db9:1:ffff:ffff:ffff:ffff:ffff,AS,JP,Tokyo,Shinjuku,35.69,139.7

        """
    static func metadata(month: String = "2026-10") -> GeoMetadata {
        GeoMetadata(
            sourceURL: "https://download.db-ip.com/free/dbip-city-lite-\(month).csv.gz", sourceFileName: "x.csv.gz",
            sourceSHA256: String(repeating: "ab", count: 32), datasetMonth: month,
            builtAt: Date(timeIntervalSince1970: 1_790_000_000))
    }
    static func build(_ csv: String, chunk: Int = 4096) throws -> (Data, GeoMetadata) {
        let builder = GeoDatabaseBuilder(metadata: metadata())
        let bytes = Array(csv.utf8)
        var index = 0
        while index < bytes.count {
            let end = min(bytes.count, index + chunk)
            try builder.append(Data(bytes[index..<end]))
            index = end
        }
        return try builder.finish()
    }
    static func database(_ csv: String = small) throws -> GeoDatabase { try GeoDatabase(data: try build(csv).0) }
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
    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("geo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlockCleanup(url)
        return url
    }
    nonisolated(unsafe) static var cleanup: [URL] = []
    static func addTeardownBlockCleanup(_ url: URL) { cleanup.append(url) }
    /// A CSV with `count` v4 ranges of 256 addresses each, place cycling through `places` cities, and a matching v6 part.
    static func synthetic(count: Int, places: Int = 7) -> String {
        var out = ""
        for i in 0..<count {
            let start = UInt32(16_777_216 + i * 512)  // gaps of 256 between ranges
            func dotted(_ v: UInt32) -> String { "\(v >> 24).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)" }
            out += "\(dotted(start)),\(dotted(start + 255)),EU,DE,Hesse,City\(i % places),\(50 + Double(i % places) / 100),8.5\n"
        }
        for i in 0..<count {
            let hi = UInt64(0x2001_0000_0000_0000) + UInt64(i) * 0x10000
            func v6(_ high: UInt64, low: String) -> String {
                String(format: "%x:%x:%x:%x:", (high >> 48) & 0xffff, (high >> 32) & 0xffff, (high >> 16) & 0xffff, high & 0xffff) + low
            }
            out += "\(v6(hi, low: "0:0:0:0")),\(v6(hi + 0xff, low: "ffff:ffff:ffff:ffff")),AS,JP,Tokyo,Town\(i % places),35.5,139.5\n"
        }
        return out
    }
}

class GeoTestCase: XCTestCase {
    override func tearDown() {
        for url in Fixture.cleanup { try? FileManager.default.removeItem(at: url) }
        Fixture.cleanup = []
    }
}
