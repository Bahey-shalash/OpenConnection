import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService
@testable import TrafficStats

/// The connection row on the wire, with and without the helper.
struct TrafficConnectionRowTests {
    private let app = "/Applications/VSCodium.app/Contents/MacOS/Electron", ssh = "/usr/bin/ssh"

    @Test("the row wire format is compatible in both directions")
    func rowWireFormatIsCompatibleInBothDirections() throws {
        var row = TrafficConnectionRow(
            connectionID: "c", process: app, host: nil, domain: nil, remoteAddress: nil, remotePort: 22, ruleID: nil, outcome: .allowed,
            firstSeen: 1, lastSeen: 2, closedAt: nil, bytesIn: 0, bytesOut: 0)
        #expect(row.via == nil)
        let direct = try WireCoding.encoder.encode(row)
        let text = String(decoding: direct, as: UTF8.self)
        #expect(!["via", "direction", "transport"].contains { text.contains($0) }, "absent when not known, so old peers see the old shape")
        row.via = ssh
        row.direction = .incoming
        row.transport = .udp
        #expect(try WireCoding.decoder.decode(TrafficConnectionRow.self, from: WireCoding.encoder.encode(row)) == row)
        // A row from an older service has none of these keys.
        let old = try WireCoding.decoder.decode(TrafficConnectionRow.self, from: direct)
        #expect(old.via == nil && old.direction == nil && old.transport == nil)
    }

    @Test("a row says how the connection went, unless the store does not know", arguments: [FlowTransport.tcp, .udp, .icmp, .other])
    func aRowSaysHowTheConnectionWent(transport: FlowTransport) {
        var summary = ConnectionSummary(
            connectionID: "c", codeIdentity: app, host: nil, domain: nil, remoteAddress: "192.0.2.1", remotePort: 22, ruleID: nil, outcome: .allowed,
            firstSeen: 1, lastSeen: 2, closedAt: nil, bytesIn: 0, bytesOut: 0)
        let unknown = TrafficQueryMapping.row(summary, location: nil)
        #expect(unknown.direction == nil && unknown.transport == nil, "a connection recorded before the store kept it")
        summary.detail = ConnectionDetail(processInstanceID: "p", transport: transport, direction: .incoming, startedAt: 1)
        let row = TrafficQueryMapping.row(summary, location: nil)
        #expect(row.direction == .incoming)
        #expect(row.transport?.rawValue == "\(transport)")
    }
}
