import CryptoKit
import XCTest
import PolicyWire

@testable import ConnectionHistory

/// Golden `history-rich.enc`: a D41 archive of two users with hidden baselines and an idle open flow, sealed with the fixed test key
/// (32 bytes of 0x01) and a fixed salt. It is recorded with today's store before the store is retired, so the one-time import of the
/// legacy archive (history-store-design.md, section 4) is tested against bytes this code wrote.
final class RichHistoryArchiveGoldenTests: XCTestCase, @unchecked Sendable {
    private let key = SymmetricKey(data: Data(repeating: 0x01, count: 32))
    private let salt = Data(repeating: 0x5A, count: 32)
    private let topic = "ConnectionHistory"
    private let fileName = "history-rich.enc"
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)

    private func descriptor(_ id: String, user: UInt32, path: String, address: String, verdict: HistoricalVerdict = .allowed, at offset: TimeInterval)
        -> ConnectionDescriptor
    {
        ConnectionDescriptor(
            flowID: id, userID: user, processInstanceID: "audit-token:\(user)-\(id)", executablePath: path, remoteAddress: address, remotePort: 443,
            verifiedHostnames: ["\(id).example.org", "alias.\(id).example.org"], assertedHostname: "asserted.example.org",
            transport: verdict == .denied ? .udp : .tcp, startedAt: origin.addingTimeInterval(offset), historicalVerdict: verdict,
            historicalRuleID: verdict == .denied ? nil : "rule-\(user)")
    }

    private func observation(_ sequence: UInt64, at offset: TimeInterval, sent: UInt64, received: UInt64, closed: Bool = false) -> TrafficObservation {
        TrafficObservation(sequence: sequence, observedAt: origin.addingTimeInterval(offset), sent: sent, received: received, closed: closed)
    }

    override func setUp() async throws {
        guard GoldenFile.isRecording else { return }
        let state = HistoryState(limits: HistoryLimits(), salt: salt, watermark: Date(timeIntervalSince1970: 0))
        let store = try ConnectionHistoryStore(restoring: state)
        let alpha = "/Applications/Alpha.app/Contents/MacOS/Alpha"
        // User 501: a closed flow, an idle open flow reported once, a flow hidden after two reports, and a denied flow.
        try await store.open(descriptor("closed", user: 501, path: alpha, address: "203.0.113.1", at: 0), now: origin)
        try await store.observe(flowID: "closed", userID: 501, observation(1, at: 2, sent: 10, received: 100), now: origin.addingTimeInterval(2))
        try await store.observe(
            flowID: "closed", userID: 501, observation(2, at: 70, sent: 30, received: 900, closed: true), now: origin.addingTimeInterval(70))
        try await store.open(descriptor("idle", user: 501, path: alpha, address: "203.0.113.2", at: 5), now: origin.addingTimeInterval(5))
        try await store.observe(flowID: "idle", userID: 501, observation(1, at: 6, sent: 1, received: 2), now: origin.addingTimeInterval(6))
        try await store.open(descriptor("secret", user: 501, path: alpha, address: "203.0.113.3", at: 10), now: origin.addingTimeInterval(10))
        try await store.observe(flowID: "secret", userID: 501, observation(1, at: 11, sent: 5, received: 50), now: origin.addingTimeInterval(11))
        try await store.observe(flowID: "secret", userID: 501, observation(2, at: 20, sent: 6, received: 60), now: origin.addingTimeInterval(20))
        try await store.hide(flowID: "secret", userID: 501, now: origin.addingTimeInterval(30))
        try await store.open(
            descriptor("blocked", user: 501, path: alpha, address: "198.51.100.9", verdict: .denied, at: 40), now: origin.addingTimeInterval(40))
        try await store.observe(
            flowID: "blocked", userID: 501, observation(1, at: 40, sent: 0, received: 0, closed: true), now: origin.addingTimeInterval(40))
        // User 502: one visible flow, and one hidden before it was ever reported.
        try await store.open(descriptor("beta", user: 502, path: "/usr/local/bin/beta", address: "192.0.2.4", at: 50), now: origin.addingTimeInterval(50))
        try await store.observe(flowID: "beta", userID: 502, observation(1, at: 3_700, sent: 7, received: 8), now: origin.addingTimeInterval(3_700))
        try await store.open(
            descriptor("quiet", user: 502, path: "/usr/local/bin/beta", address: "192.0.2.5", at: 60), now: origin.addingTimeInterval(60))
        try await store.hide(flowID: "quiet", userID: 502, now: origin.addingTimeInterval(3_800))
        let archive = try await store.encryptedArchive(using: key)
        try GoldenFile.record(archive, topic, fileName)
    }

    /// The fixture restores with what it was recorded with: two users' visible flows, totals and both hidden baselines.
    func testCommittedRichArchiveRestores() async throws {
        let store = try ConnectionHistoryStore.restore(encryptedArchive: try GoldenFile.read(topic, fileName), using: key)
        let now = origin.addingTimeInterval(3_800)
        let alpha = try await store.snapshot(viewerUID: 501, now: now)
        XCTAssertEqual(alpha.connections.map(\.descriptor.flowID), ["closed", "idle", "blocked"])
        XCTAssertEqual(alpha.connections.map { $0.latest?.closed }, [true, false, true])
        let cumulative = alpha.connections.map { $0.latest?.cumulative }
        XCTAssertEqual(cumulative, [TrafficCounter(sent: 30, received: 900), TrafficCounter(sent: 1, received: 2), TrafficCounter()])
        XCTAssertEqual(alpha.connections.map(\.descriptor.historicalVerdict), [.allowed, .allowed, .denied])
        XCTAssertEqual(alpha.connections[0].descriptor.verifiedHostnames, ["closed.example.org", "alias.closed.example.org"])
        XCTAssertEqual(alpha.totalTraffic, TrafficCounter(sent: 37, received: 962))
        XCTAssertEqual(alpha.hiddenTraffic, TrafficCounter(sent: 6, received: 60))
        XCTAssertEqual(alpha.connectionsOpened, 4)
        XCTAssertEqual(alpha.hiddenConnections, 1)
        let beta = try await store.snapshot(viewerUID: 502, now: now)
        XCTAssertEqual(beta.connections.map(\.descriptor.flowID), ["beta"])
        XCTAssertEqual(beta.connectionsOpened, 2)
        XCTAssertEqual(beta.hiddenConnections, 1)
        XCTAssertEqual(beta.hiddenTraffic, TrafficCounter())
    }

    /// The hidden baselines are keyed by SHA-256 of the archive's salt and "uid|id" (the import matches rows by this digest).
    func testHiddenBaselinesAreKeyedByTheSaltedDigest() async throws {
        let store = try ConnectionHistoryStore.restore(encryptedArchive: try GoldenFile.read(topic, fileName), using: key)
        let state = await store.state
        XCTAssertEqual(state.salt, salt)
        let expected = ["501|secret", "502|quiet"].map { SHA256.hash(data: salt + Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(Set(state.hidden.keys), Set(expected))
        XCTAssertEqual(state.hidden[expected[0]]?.latest?.cumulative, TrafficCounter(sent: 6, received: 60))
        XCTAssertNil(state.hidden[expected[1]]?.latest)
        XCTAssertEqual(state.users.keys.sorted(), [501, 502])
    }
}
