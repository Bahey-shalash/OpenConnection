import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import Testing
import TrafficStats

@testable import PolicyService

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
        #expect(!(String(decoding: direct, as: UTF8.self).contains("via")), "absent when there is no helper, so old peers see the old shape")
        row.via = ssh
        #expect(try WireCoding.decoder.decode(TrafficConnectionRow.self, from: WireCoding.encoder.encode(row)) == row)
        // A row from an older service has no `via` key.
        #expect(try WireCoding.decoder.decode(TrafficConnectionRow.self, from: direct).via == nil)
    }
}
