import CryptoKit
import XCTest

@testable import TrafficStats

/// The read-only decoder of the retired store's archive (invariants.md D41), against the two archives that store wrote before it
/// went: `history.enc` and `history-rich.enc` (key 32 bytes of 0x01, salt 32 bytes of 0x5A). The envelope tests moved here from
/// the retired store's own tests.
final class LegacyConnectionHistoryArchiveTests: XCTestCase {
    private let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    private let topic = "ConnectionHistory"
    private let origin: Int64 = 1_800_000_000

    private func archive(_ name: String) throws -> LegacyConnectionHistoryArchive {
        try LegacyConnectionHistoryArchive(archive: try GoldenFile.read(topic, name), key: key)
    }

    func testTheSmallArchiveReadsItsVisibleFlowAndItsHiddenOne() throws {
        let a = try archive("history.enc")
        XCTAssertEqual(a.flows.map(\.flowID), ["flow-visible"])
        let flow = try XCTUnwrap(a.flows.first)
        XCTAssertEqual(flow.userID, 501)
        XCTAssertEqual(flow.executablePath, "/Applications/Example.app/Contents/MacOS/Example")
        XCTAssertEqual(flow.remoteAddress, "203.0.113.3")
        XCTAssertEqual(flow.remotePort, 443)
        XCTAssertEqual(flow.ruleID, "rule-1")
        XCTAssertEqual(flow.verdict, .allowed)
        XCTAssertEqual(
            flow.detail,
            ConnectionDetail(
                processInstanceID: "process-instance-1", assertedHostname: "asserted.example", verifiedHostnames: ["host.example"], transport: .tcp,
                direction: .outgoing, startedAt: origin))
        XCTAssertEqual(flow.latest, .init(sequence: 1, observedAt: origin + 5, bytesIn: 11, bytesOut: 7, closed: false))
        XCTAssertEqual(flow.traffic, [.init(at: origin + 5, bytesIn: 11, bytesOut: 7)], "the 1 s tier still held the report")
        XCTAssertEqual(a.hiddenDigests, [a.hiddenDigest(flowID: "flow-hidden", userID: 501)])
        XCTAssertEqual(a.revision, 5)
    }

    func testTheRichArchiveReadsTwoUsersWithTheirDetailAndBytes() throws {
        let a = try archive("history-rich.enc")
        XCTAssertEqual(a.salt, Data(repeating: 0x5A, count: 32))
        XCTAssertEqual(a.flows.map { "\($0.userID) \($0.flowID)" }, ["501 blocked", "501 closed", "501 idle", "502 beta"])
        let byID = Dictionary(uniqueKeysWithValues: a.flows.map { ($0.flowID, $0) })
        let closed = try XCTUnwrap(byID["closed"])
        XCTAssertEqual(closed.detail.verifiedHostnames, ["closed.example.org", "alias.closed.example.org"])
        XCTAssertEqual(closed.detail.assertedHostname, "asserted.example.org")
        XCTAssertEqual(closed.detail.processInstanceID, "audit-token:501-closed")
        XCTAssertEqual(closed.ruleID, "rule-501")
        XCTAssertEqual(closed.latest, .init(sequence: 2, observedAt: origin + 70, bytesIn: 900, bytesOut: 30, closed: true))
        // Only the day tier still held these reports when the archive was written: one slice per minute.
        XCTAssertEqual(closed.traffic, [.init(at: origin, bytesIn: 100, bytesOut: 10), .init(at: origin + 60, bytesIn: 800, bytesOut: 20)])
        let blocked = try XCTUnwrap(byID["blocked"])
        XCTAssertEqual(blocked.verdict, .denied)
        XCTAssertNil(blocked.ruleID)
        XCTAssertEqual(blocked.detail.transport, .udp)
        XCTAssertEqual(blocked.traffic, [])
        XCTAssertEqual(byID["idle"]?.latest?.closed, false)
        XCTAssertEqual(byID["beta"]?.traffic, [.init(at: origin + 3_700, bytesIn: 8, bytesOut: 7)], "a report the 1 s tier still held")
        XCTAssertEqual(byID["idle"]?.traffic, [.init(at: origin + 5, bytesIn: 2, bytesOut: 1)], "a minute that began before the flow is placed at its start")
        for flow in a.flows {
            XCTAssertEqual(flow.traffic.reduce(0) { $0 + $1.bytesIn }, flow.latest?.bytesIn ?? 0, flow.flowID)
            XCTAssertEqual(flow.traffic.reduce(0) { $0 + $1.bytesOut }, flow.latest?.bytesOut ?? 0, flow.flowID)
        }
        // SHA-256 of the salt and "uid|id", as the retired store kept them.
        let expected = ["501|secret", "502|quiet"].map { SHA256.hash(data: a.salt + Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(a.hiddenDigests, Set(expected))
        XCTAssertEqual(a.hiddenDigest(flowID: "secret", userID: 501), expected[0])
    }

    /// Pins invariants.md D41: envelope keys, format name, version 1, the authenticated data `format NUL version NUL revision`, and
    /// the state's keys with dates in milliseconds.
    func testEnvelopeAndStateKeys() throws {
        let data = try GoldenFile.read(topic, "history.enc")
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["format", "version", "revision", "sealed"])
        XCTAssertEqual(envelope["format"] as? String, "OpenConnection.History")
        XCTAssertEqual(envelope["version"] as? Int, 1)
        let revision = try XCTUnwrap(envelope["revision"] as? Int)
        XCTAssertEqual(revision, 5, "open, open, observe, observe and hide each raised the revision")
        let sealed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(envelope["sealed"] as? String)))
        let authenticated = Data("OpenConnection.History\u{0}1\u{0}\(revision)".utf8)
        let plaintext = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key, authenticating: authenticated)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["hidden", "limits", "revision", "salt", "users", "visible", "watermark"])
        XCTAssertEqual(object["watermark"] as? Int64, 1_800_000_010_000, "dates are milliseconds since 1970")
    }

    /// Pins invariants.md D41: another version or format is refused, the authenticated revision cannot be edited, and the key must
    /// be the history key.
    func testOtherVersionFormatRevisionAndKeyAreRefused() throws {
        let data = try GoldenFile.read(topic, "history.enc")
        func edited(_ field: String, _ value: Any) throws -> Data {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object[field] = value
            return try JSONSerialization.data(withJSONObject: object)
        }
        func refusal(_ bytes: Data, key: SymmetricKey? = nil) -> TrafficStatsError? {
            do {
                _ = try LegacyConnectionHistoryArchive(archive: bytes, key: key ?? self.key)
                return nil
            } catch { return error as? TrafficStatsError }
        }
        XCTAssertEqual(refusal(try edited("version", 2)), .unsupportedVersion)
        XCTAssertEqual(refusal(try edited("format", "Other")), .corrupt("legacy archive envelope"))
        XCTAssertEqual(refusal(try edited("revision", 6)), .wrongKeyOrCorrupt)
        XCTAssertEqual(refusal(data, key: SymmetricKey(data: Data(repeating: 0x02, count: 32))), .wrongKeyOrCorrupt)
        XCTAssertEqual(refusal(Data("not json".utf8)), .corrupt("legacy archive envelope"))
        XCTAssertEqual(refusal(Data(count: LegacyConnectionHistoryArchive.maximumBytes + 1)), .corrupt("legacy archive size"))
    }
}
