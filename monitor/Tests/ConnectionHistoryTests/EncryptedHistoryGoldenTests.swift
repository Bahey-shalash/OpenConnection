import CryptoKit
import XCTest
import PolicyWire

@testable import ConnectionHistory

/// Golden `history.enc` archive sealed with the fixed test key (32 bytes of 0x01).
final class EncryptedHistoryGoldenTests: XCTestCase, @unchecked Sendable {
    private let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    private let topic = "ConnectionHistory"
    private let fileName = "history.enc"
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)

    private func descriptor(_ id: String) -> ConnectionDescriptor {
        ConnectionDescriptor(
            flowID: id, userID: 501, processInstanceID: "process-instance-1", executablePath: "/Applications/Example.app/Contents/MacOS/Example",
            remoteAddress: "203.0.113.3", remotePort: 443, verifiedHostnames: ["host.example"], assertedHostname: "asserted.example",
            startedAt: origin, historicalVerdict: .allowed, historicalRuleID: "rule-1")
    }

    override func setUp() async throws {
        guard GoldenFile.isRecording else { return }
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor("flow-visible"), now: origin)
        try await store.open(descriptor("flow-hidden"), now: origin)
        let first = TrafficObservation(sequence: 1, observedAt: origin.addingTimeInterval(5), sent: 7, received: 11)
        try await store.observe(flowID: "flow-visible", userID: 501, first, now: origin.addingTimeInterval(5))
        let second = TrafficObservation(sequence: 1, observedAt: origin.addingTimeInterval(6), sent: 3, received: 5)
        try await store.observe(flowID: "flow-hidden", userID: 501, second, now: origin.addingTimeInterval(6))
        try await store.hide(flowID: "flow-hidden", userID: 501, now: origin.addingTimeInterval(10))
        let archive = try await store.encryptedArchive(using: key)
        try GoldenFile.record(archive, topic, fileName)
    }

    /// Pins invariants.md D41: the committed archive restores, with the visible flow, the hidden totals and the user counters.
    func testCommittedArchiveRestores() async throws {
        let store = try ConnectionHistoryStore.restore(encryptedArchive: try GoldenFile.read(topic, fileName), using: key)
        let view = try await store.snapshot(viewerUID: 501, now: origin.addingTimeInterval(10))
        XCTAssertEqual(view.connections.map(\.descriptor.flowID), ["flow-visible"])
        XCTAssertEqual(view.totalTraffic, TrafficCounter(sent: 10, received: 16))
        XCTAssertEqual(view.hiddenTraffic, TrafficCounter(sent: 3, received: 5))
        XCTAssertEqual(view.connectionsOpened, 2)
        XCTAssertEqual(view.hiddenConnections, 1)
        XCTAssertEqual(view.connections[0].descriptor.historicalRuleID, "rule-1")
    }

    /// Pins invariants.md D41: envelope keys, format name, version 1 and the authenticated data `format NUL version NUL revision`.
    func testEnvelopeAndPlaintextKeys() async throws {
        let data = try GoldenFile.read(topic, fileName)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["format", "version", "revision", "sealed"])
        XCTAssertEqual(envelope["format"] as? String, "OpenConnection.History")
        XCTAssertEqual(envelope["version"] as? Int, 1)
        let revision = try XCTUnwrap(envelope["revision"] as? Int)
        XCTAssertEqual(revision, 5, "open, open, observe, observe and hide each raise the revision")
        let sealed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(envelope["sealed"] as? String)))
        let authenticated = Data("OpenConnection.History\u{0}1\u{0}\(revision)".utf8)
        let plaintext = try AES.GCM.open(try AES.GCM.SealedBox(combined: sealed), using: key, authenticating: authenticated)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["hidden", "limits", "revision", "salt", "users", "visible", "watermark"])
        XCTAssertEqual(object["watermark"] as? Int64, 1_800_000_010_000, "dates are milliseconds since 1970")
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(object["salt"] as? String))?.count, 32)
        // Re-encoding the restored state gives the committed plaintext byte for byte.
        let restored = try ConnectionHistoryStore.restore(encryptedArchive: data, using: key)
        let state = await restored.state
        XCTAssertEqual(try ConnectionHistoryStore.encodePlaintext(state), plaintext)
    }

    /// Pins invariants.md D41: another version or format name is refused, and the authenticated revision cannot be edited.
    func testOtherVersionFormatAndRevisionAreRefused() throws {
        let data = try GoldenFile.read(topic, fileName)
        func edited(_ field: String, _ value: Any) throws -> Data {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object[field] = value
            return try JSONSerialization.data(withJSONObject: object)
        }
        XCTAssertThrowsError(try ConnectionHistoryStore.restore(encryptedArchive: try edited("version", 2), using: key)) {
            XCTAssertEqual($0 as? HistoryError, .unsupportedVersion)
        }
        XCTAssertThrowsError(try ConnectionHistoryStore.restore(encryptedArchive: try edited("format", "Other"), using: key)) {
            XCTAssertEqual($0 as? HistoryError, .archiveInvalid)
        }
        XCTAssertThrowsError(try ConnectionHistoryStore.restore(encryptedArchive: try edited("revision", 6), using: key))
    }
}
