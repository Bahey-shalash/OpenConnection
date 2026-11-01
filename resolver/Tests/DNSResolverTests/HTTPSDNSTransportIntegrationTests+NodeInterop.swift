import Foundation
import Testing

@testable import DNSResolver

// Interoperability against Node's independent HTTP/2 and HTTP/1.1 implementation (not our server code), run as a child process on
// loopback. Skipped when `node` is not installed.

private func nodeURL() -> URL? {
    for path in ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"] where FileManager.default.isExecutableFile(atPath: path) {
        return URL(fileURLWithPath: path)
    }
    return nil
}

extension HTTPSDNSTransportIntegrationTests {
    private func startNode() throws -> (Process, UInt16, FileHandle) {
        guard let node = nodeURL() else { try Test.cancel("node is not installed") }
        let fixtures = try #require(Bundle.module.url(forResource: "interop-doh-server", withExtension: "js", subdirectory: "Fixtures"))
            .deletingLastPathComponent()
        let process = Process()
        process.executableURL = node
        process.arguments = [
            fixtures.appendingPathComponent("interop-doh-server.js").path, fixtures.appendingPathComponent("test-leaf-key.pem").path,
            fixtures.appendingPathComponent("test-leaf.pem").path
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        var text = ""
        let deadline = Date().addingTimeInterval(10)
        while !text.contains("\n"), Date() < deadline {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }  // the child closed its output without announcing a port
            text += String(decoding: chunk, as: UTF8.self)
        }
        guard text.hasPrefix("READY "), let port = UInt16(text.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            process.terminate()
            try Test.cancel("node server did not start: \(text)")
        }
        return (process, port, pipe.fileHandleForReading)
    }
    /// The request records the child prints, one JSON line each; reads until `count` lines have arrived.
    private func seenRequests(_ handle: FileHandle, count: Int) -> [[String: Any]] {
        var text = ""
        while text.split(separator: "\n").count < count {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            text += String(decoding: chunk, as: UTF8.self)
        }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    @Test("the client interoperates with Node over HTTP/2 and HTTP/1.1", .enabled(if: nodeURL() != nil, "node is not installed"))
    func clientInteroperatesWithNodeOverHTTP2AndHTTP11() async throws {
        let (process, port, output) = try startNode()
        defer { process.terminate() }
        let url = URL(string: "https://resolver.test:\(port)/dns-query")!
        let endpoint = try ResolverEndpoint(kind: .https, host: "resolver.test", port: port, url: url, bootstrapAddress: "127.0.0.1")
        let query = queryPacket(id: 0x3141)
        for protocols in [["h2", "http/1.1"], ["http/1.1"]] {
            let transport = try transport(protocols: protocols)
            let response = try await transport.exchange(query, endpoint: endpoint, timeout: 5)
            #expect(response == queryPacket(id: 0x3141, response: true), "\(protocols)")
        }
        let seen = seenRequests(output, count: 2)
        #expect(seen.count == 2)
        #expect(seen.first?["httpVersion"] as? String == "2.0")
        #expect(seen.first?["alpn"] as? String == "h2")
        #expect(seen.last?["httpVersion"] as? String == "1.1")
        #expect(seen.last?["alpn"] as? String == "http/1.1")
        for request in seen {
            #expect(request["sni"] as? String == "resolver.test")
            #expect(request["method"] as? String == "POST")
            #expect(request["authority"] as? String == "resolver.test:\(port)")
            #expect(request["path"] as? String == "/dns-query")
            #expect(request["contentType"] as? String == "application/dns-message")
            #expect(request["bodyLength"] as? Int == query.count)
        }
    }
}
