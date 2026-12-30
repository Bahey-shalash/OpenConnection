import Foundation
import SharedTestSupport
import Testing

@testable import PolicyCore

/// DNS answers, lists and backups come from others. However damaged they are, the readers refuse them or read them, and never crash.
struct DamagedForeignDataTests {
    private static let answers = [
        DNSFixture.response(
            answers: [
                .init(owner: "app.example", ttl: 300, value: .cname("edge.example.net")), .init(owner: "edge.example.net", ttl: 60, value: .a([192, 0, 2, 1])),
                .init(owner: "edge.example.net", ttl: 60, value: .aaaa(Array(repeating: 1, count: 16)))
            ], additionals: [.init(owner: "", ttl: 0x0100_0000, value: .opaque(type: 41, bytes: [0, 10, 0, 2, 1, 2]))]),
        DNSFixture.response(code: 3, authorities: [.init(owner: "example", ttl: 300, value: .soa(zone: "example", minimum: 60))]),
        DNSFixture.query()
    ]

    @Test("damaged DNS messages never crash the reader, nor what reads its result")
    func damagedDNS() {
        var read = 0
        DamagedInput.forEach(Self.answers, rounds: 8_000) { data, _ in
            guard let message = try? DNSWireParser.parse(data) else { return }
            read += 1
            _ = (message.responseCode, message.opcode, message.isTruncated)
            for name in message.questions.map(\.name) + (message.answers + message.authorities + message.additionals).map(\.name) { _ = name.isWithin(name) }
        }
        #expect(read > 200)
    }

    @Test("damaged lists never crash the reader, in any of their forms")
    func damagedLists() {
        let samples = [
            "0.0.0.0 ads.example tracker.example\n127.0.0.1 localhost\n# comment\n", "||ads.example^$third-party\n@@||good.example^\n! comment\n",
            "ads.example\n*.tracker.example\n\u{FEFF}m\u{FC}ller.example\r\nxn--mller-kva.example\r", "local=/ads.example/\naddress=/tracker.example/0.0.0.0\n"
        ].map { Data($0.utf8) }
        var read = 0
        DamagedInput.forEach(samples, rounds: 4_000) { data, _ in if (try? BlocklistParser.parse(data)) != nil { read += 1 } }
        #expect(read > 200)
    }

    @Test("damaged rule groups and backups of Little Snitch never crash the importers")
    func damagedImports() {
        let samples = [LSRulesFixture.everything, LSBackupFixture.specBackup].map { Data($0.utf8) }
        var read = 0
        DamagedInput.forEach(samples, rounds: 2_000) { data, _ in
            if (try? StrictJSON.parse(data)) != nil { read += 1 }
            _ = LSRulesImporter.validate(data)
            _ = try? LSBackup.decode(data)
        }
        #expect(read > 50)
    }
}
