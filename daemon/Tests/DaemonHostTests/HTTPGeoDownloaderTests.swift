import FileSystemPort
import Foundation
import GeoLookup
import HTTPTransport
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import DaemonHost

struct HTTPGeoDownloaderTests {
    private let scratch = ScratchFolder("daemon-geo-downloader")
    private let network = ScriptedHTTPTransport()
    private static let largeBody = Data((0..<50_000).map { UInt8($0 % 251) })

    private func downloader() -> HTTPGeoDownloader { HTTPGeoDownloader(transport: network, fileSystem: LiveFileSystem()) }

    private func downloadURL() throws -> URL { try #require(GeoSource.downloadURL(month: "2027-01")) }

    private struct Refusal: Sendable, CustomTestStringConvertible {
        var name: String
        var error: GeoError
        var reply: ScriptedHTTPTransport.Reply
        var maximumBytes: Int64 = 1_000_000
        var testDescription: String { name }
    }

    private static let refusals: [Refusal] = [
        Refusal(name: "not found", error: .notFound, reply: .response(status: 404)),
        Refusal(name: "server error", error: .downloadFailed("HTTP status 500"), reply: .response(status: 500, body: Data("oops".utf8))),
        Refusal(name: "not modified", error: .downloadFailed("HTTP status 304"), reply: .response(status: 304)),
        Refusal(
            name: "redirect to another host", error: .downloadRefused("redirect refused"),
            reply: .redirect(to: URL(string: "https://evil.example/file.gz")!)),
        Refusal(
            name: "redirect on the download host", error: .downloadRefused("redirect refused"),
            reply: .redirect(to: URL(string: "https://download.db-ip.com/free/other.csv.gz")!)),
        Refusal(
            name: "body over the limit", error: .downloadRefused("larger than 1000 bytes"), reply: .response(status: 200, body: largeBody),
            maximumBytes: 1_000),
        Refusal(
            name: "transport body limit", error: .downloadRefused("larger than 1000 bytes"), reply: .failure(.bodyTooLarge(limit: 1_000)),
            maximumBytes: 1_000),
        Refusal(name: "cannot connect", error: .downloadFailed("network error"), reply: .failure(.transport("cannot connect"))),
        Refusal(name: "timed out", error: .downloadFailed("network error: timed out"), reply: .failure(.timedOut))
    ]

    @Test("a file is stored and the download names itself")
    func fileIsStoredAndTheDownloadNamesItself() async throws {
        let target = try scratch.privateDirectory().appendingPathComponent("out.gz")
        let url = try downloadURL()
        network.set(url, .response(status: 200, body: Self.largeBody))
        try await downloader().download(url, to: target, maximumBytes: 1_000_000)
        #expect(try Data(contentsOf: target) == Self.largeBody)
        #expect(network.requests.map(\.url) == [url])
        #expect(network.requests.first?.headers["User-Agent"] == "OpenConnection-GeoUpdater/1", "the download names itself as before")
        #expect(network.requests.first?.totalTimeout == 1_800)
    }

    @Test("a refused or failed download leaves nothing behind", arguments: refusals)
    private func refusedOrFailedDownloadLeavesNothingBehind(refusal: Refusal) async throws {
        let target = try scratch.privateDirectory().appendingPathComponent("out.gz")
        let url = try downloadURL()
        network.set(url, refusal.reply)
        await #expect(throws: refusal.error, "\(refusal.name)") {
            try await downloader().download(url, to: target, maximumBytes: refusal.maximumBytes)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path), "nothing is left behind")
    }

    @Test(
        "an address outside the DB-IP host never reaches the network",
        arguments: [
            "http://download.db-ip.com/free/x.csv.gz", "https://example.com/x.csv.gz", "https://download.db-ip.com.evil.example/x",
            "https://user@download.db-ip.com/x", "file:///etc/passwd"
        ])
    func addressOutsideTheDBIPHostNeverReachesTheNetwork(address: String) async throws {
        let target = try scratch.privateDirectory().appendingPathComponent("out.gz")
        let before = network.requests.count
        await #expect(throws: GeoError.downloadRefused("only https://download.db-ip.com is allowed"), "\(address)") {
            try await downloader().download(URL(string: address)!, to: target, maximumBytes: 1_000_000)
        }
        #expect(network.requests.count == before)
    }
}
