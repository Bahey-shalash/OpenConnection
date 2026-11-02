import CryptoKit
import Foundation
import SharedTestSupport
import Testing

@testable import TrafficStats

/// The read-only decoder of the retired store's archive (invariants.md D41), against the two archives that store wrote before it
/// went: `history.enc` and `history-rich.enc` (key 32 bytes of 0x01, salt 32 bytes of 0x5A). The envelope tests moved here from
/// the retired store's own tests.
struct LegacyConnectionHistoryArchiveTests {
    private let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    private let topic = "ConnectionHistory"
    private let origin: Int64 = 1_800_000_000
    private func archive(_ name: String) throws -> LegacyConnectionHistoryArchive {
        try LegacyConnectionHistoryArchive(archive: try GoldenFile.read(topic, name), key: key)
    }

    @Test("the small archive reads its visible flow and its hidden one")
    func theSmallArchiveReadsItsVisibleFlowAndItsHiddenOne() throws {
        let a = try archive("history.enc")
        #expect(a.flows.map(\.flowID) == ["flow-visible"])
        let flow = try #require(a.flows.first)
        #expect(flow.userID == 501)
        #expect(flow.executablePath == "/Applications/Example.app/Contents/MacOS/Example")
        #expect(flow.remoteAddress == "203.0.113.3")
        #expect(flow.remotePort == 443)
        #expect(flow.ruleID == "rule-1")
        #expect(flow.verdict == .allowed)
        #expect(
            flow.detail
                == ConnectionDetail(
                    processInstanceID: "process-instance-1", assertedHostname: "asserted.example", verifiedHostnames: ["host.example"], transport: .tcp,
                    direction: .outgoing, startedAt: origin))
        #expect(flow.latest == .init(sequence: 1, observedAt: origin + 5, bytesIn: 11, bytesOut: 7, closed: false))
        #expect(flow.traffic == [.init(at: origin + 5, bytesIn: 11, bytesOut: 7)], "the 1 s tier still held the report")
        #expect(a.hiddenDigests == [a.hiddenDigest(flowID: "flow-hidden", userID: 501)])
        #expect(a.revision == 5)
    }

    @Test("the rich archive reads two users with their detail and bytes")
    func theRichArchiveReadsTwoUsersWithTheirDetailAndBytes() throws {
        let a = try archive("history-rich.enc")
        #expect(a.salt == Data(repeating: 0x5A, count: 32))
        #expect(a.flows.map { "\($0.userID) \($0.flowID)" } == ["501 blocked", "501 closed", "501 idle", "502 beta"])
        let byID = Dictionary(uniqueKeysWithValues: a.flows.map { ($0.flowID, $0) })
        let closed = try #require(byID["closed"])
        #expect(closed.detail.verifiedHostnames == ["closed.example.org", "alias.closed.example.org"])
        #expect(closed.detail.assertedHostname == "asserted.example.org")
        #expect(closed.detail.processInstanceID == "audit-token:501-closed")
        #expect(closed.ruleID == "rule-501")
        #expect(closed.latest == .init(sequence: 2, observedAt: origin + 70, bytesIn: 900, bytesOut: 30, closed: true))
        // Only the day tier still held these reports when the archive was written: one slice per minute.
        #expect(closed.traffic == [.init(at: origin, bytesIn: 100, bytesOut: 10), .init(at: origin + 60, bytesIn: 800, bytesOut: 20)])
        let blocked = try #require(byID["blocked"])
        #expect(blocked.verdict == .denied)
        #expect(blocked.ruleID == nil)
        #expect(blocked.detail.transport == .udp)
        #expect(blocked.traffic == [])
        #expect(byID["idle"]?.latest?.closed == false)
        #expect(byID["beta"]?.traffic == [.init(at: origin + 3_700, bytesIn: 8, bytesOut: 7)], "a report the 1 s tier still held")
        #expect(byID["idle"]?.traffic == [.init(at: origin + 5, bytesIn: 2, bytesOut: 1)], "a minute that began before the flow is placed at its start")
        for flow in a.flows {
            #expect(flow.traffic.reduce(0) { $0 + $1.bytesIn } == (flow.latest?.bytesIn ?? 0), "\(flow.flowID)")
            #expect(flow.traffic.reduce(0) { $0 + $1.bytesOut } == (flow.latest?.bytesOut ?? 0), "\(flow.flowID)")
        }
        // SHA-256 of the salt and "uid|id", as the retired store kept them.
        let expected = ["501|secret", "502|quiet"].map { SHA256.hash(data: a.salt + Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        #expect(a.hiddenDigests == Set(expected))
        #expect(a.hiddenDigest(flowID: "secret", userID: 501) == expected[0])
    }

    /// Pins invariants.md D41: envelope keys, format name, version 1, the authenticated data `format NUL version NUL revision`, and
    /// the state's keys with dates in milliseconds.
    @Test("the archive envelope and its state carry the documented keys")
    func archiveEnvelopeAndStateCarryTheDocumentedKeys() throws {
        let data = try GoldenFile.read(topic, "history.enc")
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(envelope.keys) == ["format", "version", "revision", "sealed"])
        #expect((envelope["format"] as? String) == "OpenConnection.History")
        #expect((envelope["version"] as? Int) == 1)
        let revision = try #require(envelope["revision"] as? Int)
        #expect(revision == 5, "open, open, observe, observe and hide each raised the revision")
        let sealedText = try #require(envelope["sealed"] as? String)
        let sealed = try #require(Data(base64Encoded: sealedText))
        let authenticated = Data("OpenConnection.History\u{0}1\u{0}\(revision)".utf8)
        let plaintext = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key, authenticating: authenticated)
        let object = try #require(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        #expect(Set(object.keys) == ["hidden", "limits", "revision", "salt", "users", "visible", "watermark"])
        #expect((object["watermark"] as? Int64) == 1_800_000_010_000, "dates are milliseconds since 1970")
    }

    /// Pins invariants.md D41: another version or format is refused, the authenticated revision cannot be edited, and the key must
    /// be the history key.
    @Test("other version format revision and key are refused")
    func otherVersionFormatRevisionAndKeyAreRefused() throws {
        let data = try GoldenFile.read(topic, "history.enc")
        func edited(_ field: String, _ value: Any) throws -> Data {
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object[field] = value
            return try JSONSerialization.data(withJSONObject: object)
        }
        func refusal(_ bytes: Data, key: SymmetricKey? = nil) -> TrafficStatsError? {
            do {
                _ = try LegacyConnectionHistoryArchive(archive: bytes, key: key ?? self.key)
                return nil
            } catch { return error as? TrafficStatsError }
        }
        #expect(refusal(try edited("version", 2)) == .unsupportedVersion)
        #expect(refusal(try edited("format", "Other")) == .corrupt("legacy archive envelope"))
        #expect(refusal(try edited("revision", 6)) == .wrongKeyOrCorrupt)
        #expect(refusal(data, key: SymmetricKey(data: Data(repeating: 0x02, count: 32))) == .wrongKeyOrCorrupt)
        #expect(refusal(Data("not json".utf8)) == .corrupt("legacy archive envelope"))
        #expect(refusal(Data(count: LegacyConnectionHistoryArchive.maximumBytes + 1)) == .corrupt("legacy archive size"))
    }
}
