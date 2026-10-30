import XCTest
import CryptoKit
import PolicyWire
@testable import ConnectionHistory

final class ConnectionHistoryTests: XCTestCase, @unchecked Sendable {
    let origin = Date(timeIntervalSince1970: 1000)
    func date(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }
    func descriptor(_ id: String = "flow-unique-1", uid: UInt32 = 501, started: Double = 0) -> ConnectionDescriptor {
        ConnectionDescriptor(
            flowID: id, userID: uid, processInstanceID: "private-process-instance-66",
            executablePath: "/Applications/PrivateExample.app/Contents/MacOS/PrivateExample", remoteAddress: "203.0.113.3", remotePort: 443,
            verifiedHostnames: ["secret-destination.example"], assertedHostname: "asserted-only.example", startedAt: date(started), historicalVerdict: .allowed,
            historicalRuleID: "historical-allow-rule")
    }
    func observation(_ sequence: UInt64, at: Double, sent: UInt64, received: UInt64, closed: Bool = false) -> TrafficObservation {
        TrafficObservation(sequence: sequence, observedAt: date(at), sent: sent, received: received, closed: closed)
    }
    func testCumulativeCountersIdempotenceAndOutOfOrderRejection() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor(), now: date(0))
        let first = observation(1, at: 1, sent: 100, received: 300)
        try await store.observe(flowID: "flow-unique-1", userID: 501, first, now: date(1))
        try await store.observe(flowID: "flow-unique-1", userID: 501, first, now: date(1))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: 150, received: 700), now: date(2))
        var view = try await store.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(view.totalTraffic, TrafficCounter(sent: 150, received: 700))
        XCTAssertEqual(view.connectionsOpened, 1)
        XCTAssertEqual(view.timeline.filter { $0.tierID == "recent" }.reduce(0) { $0 + $1.traffic.sent }, 150)
        do {
            try await store.observe(flowID: "flow-unique-1", userID: 501, observation(1, at: 3, sent: 200, received: 900), now: date(3))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .staleObservation) }
        do {
            try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: 151, received: 700), now: date(3))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .duplicateSequenceConflict) }
        do {
            try await store.observe(flowID: "flow-unique-1", userID: 501, observation(3, at: 3, sent: 149, received: 700), now: date(3))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .counterRegression) }
        view = try await store.snapshot(viewerUID: 501, now: date(3))
        XCTAssertEqual(view.totalTraffic.sent, 150)
    }
    func testHistoricalVerdictSeparateFromCurrentPolicyAndUserIsolation() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor(), now: date(0))
        try await store.open(descriptor("second-user", uid: 502), now: date(0))
        try await store.observe(flowID: "second-user", userID: 502, observation(1, at: 1, sent: 17, received: 19), now: date(1))
        let view = try await store.snapshot(viewerUID: 501, now: date(1))
        XCTAssertEqual(view.connections.map(\.descriptor.flowID), ["flow-unique-1"])
        XCTAssertEqual(view.totalTraffic.sent, 0)
        let comparison = ComparedConnection(
            historical: view.connections[0], currentPolicy: CurrentRuleProjection(currentRuleID: "new-deny", currentVerdict: .denied))
        XCTAssertEqual(comparison.historical.descriptor.historicalVerdict, .allowed)
        XCTAssertEqual(comparison.historical.descriptor.historicalRuleID, "historical-allow-rule")
        XCTAssertEqual(comparison.currentPolicy?.currentVerdict, .denied)
        let thirdUser = try await store.snapshot(viewerUID: 503, now: date(1))
        XCTAssertTrue(thirdUser.connections.isEmpty)
        do {
            try await store.hide(flowID: "flow-unique-1", userID: 502, now: date(1))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .unknownFlow) }
    }
    func testHiddenAggregationErasesDetailAndPreservesFutureDelta() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor(), now: date(0))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(1, at: 1, sent: 100, received: 200), now: date(1))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 11, sent: 150, received: 300), now: date(11))
        try await store.hide(flowID: "flow-unique-1", userID: 501, now: date(12))
        var view = try await store.snapshot(viewerUID: 501, now: date(12))
        XCTAssertTrue(view.connections.isEmpty)
        XCTAssertEqual(view.hiddenConnections, 1)
        XCTAssertEqual(view.hiddenTraffic, TrafficCounter(sent: 150, received: 300))
        XCTAssertEqual(view.hiddenTimeline.filter { $0.tierID == "recent" }.map(\.start), [date(1), date(11)])
        // Replaying an open descriptor must not reconstruct hidden identity or double count its open.
        try await store.open(descriptor(), now: date(12))
        try await store.hide(flowID: "flow-unique-1", userID: 501, now: date(12))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(3, at: 13, sent: 175, received: 350, closed: true), now: date(13))
        view = try await store.snapshot(viewerUID: 501, now: date(13))
        XCTAssertEqual(view.hiddenTraffic, TrafficCounter(sent: 175, received: 350))
        XCTAssertEqual(view.totalTraffic, view.hiddenTraffic)
        XCTAssertEqual(view.hiddenConnections, 1)
        XCTAssertEqual(view.connectionsOpened, 1)
        let state = await store.state
        let plaintext = try JSONEncoder().encode(state)
        let text = String(decoding: plaintext, as: UTF8.self)
        for secret in [
            "flow-unique-1", "private-process-instance-66", "PrivateExample", "secret-destination", "asserted-only", "203.0.113.3", "historical-allow-rule"
        ] { XCTAssertFalse(text.contains(secret), secret) }
    }
    func testCloseTerminalAndCounterOverflowTransactional() async throws {
        let store = try ConnectionHistoryStore()
        try await store.open(descriptor(), now: date(0))
        let end = observation(1, at: 1, sent: UInt64.max, received: 1, closed: true)
        try await store.observe(flowID: "flow-unique-1", userID: 501, end, now: date(1))
        try await store.observe(flowID: "flow-unique-1", userID: 501, end, now: date(1))
        do {
            try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: UInt64.max, received: 2), now: date(2))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .alreadyClosed) }
        try await store.open(descriptor("other"), now: date(2))
        do {
            try await store.observe(flowID: "other", userID: 501, observation(1, at: 2, sent: 1, received: 1), now: date(2))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .counterOverflow) }
        let view = try await store.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(view.totalTraffic.sent, UInt64.max)
        XCTAssertNil(view.connections.first(where: { $0.descriptor.flowID == "other" })?.latest)
    }
    func testTierRetentionAndClosedDetailsExpireWithoutActiveEviction() async throws {
        let limits = HistoryLimits(
            closedDetailRetentionSeconds: 20,
            tiers: [TimelineTier(id: "short", intervalSeconds: 1, retentionSeconds: 5), TimelineTier(id: "long", intervalSeconds: 10, retentionSeconds: 100)])
        let store = try ConnectionHistoryStore(limits: limits)
        try await store.open(descriptor("closed"), now: date(0))
        try await store.open(descriptor("active"), now: date(0))
        try await store.observe(flowID: "closed", userID: 501, observation(1, at: 1, sent: 100, received: 200, closed: true), now: date(1))
        let view = try await store.snapshot(viewerUID: 501, now: date(25))
        XCTAssertEqual(view.connections.map(\.descriptor.flowID), ["active"])
        XCTAssertTrue(view.timeline.filter { $0.tierID == "short" }.isEmpty)
        XCTAssertEqual(view.timeline.filter { $0.tierID == "long" }.first?.traffic.sent, 100)
        XCTAssertEqual(view.totalTraffic.sent, 100)
        do {
            try await store.open(descriptor("closed"), now: date(25))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .staleObservation) }
        // A clock stepped back is no error since BUG-MON-04: the read works on the watermark and the skew is noted.
        let stepped = try await store.snapshot(viewerUID: 501, now: date(24))
        XCTAssertEqual(stepped.connections.map(\.descriptor.flowID), ["active"])
        let skew = await store.clockSkew
        XCTAssertEqual(skew, 1)
    }
    func testCapacityAndTimelineFailureDoNotPartiallyMutate() async throws {
        let limits = HistoryLimits(
            maximumVisibleFlows: 2, maximumHiddenBaselines: 1, maximumTimelineBuckets: 2,
            tiers: [TimelineTier(id: "one", intervalSeconds: 1, retentionSeconds: 10)])
        let store = try ConnectionHistoryStore(limits: limits)
        try await store.open(descriptor(), now: date(0))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(1, at: 1, sent: 1, received: 1), now: date(1))
        do {
            try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: 2, received: 2), now: date(2))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .capacityExceeded) }
        let before = try await store.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(before.totalTraffic.sent, 1)
        try await store.hide(flowID: "flow-unique-1", userID: 501, now: date(2))
        try await store.open(descriptor("other"), now: date(2))
        do {
            try await store.hide(flowID: "other", userID: 501, now: date(2))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .capacityExceeded) }
        let after = try await store.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(after.connections.map(\.descriptor.flowID), ["other"])
    }
    func testEncryptedPersistenceWrongKeyTamperAndHiddenRestore() async throws {
        let store = try ConnectionHistoryStore()
        let key = SymmetricKey(size: .bits256)
        try await store.open(descriptor(), now: date(0))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(1, at: 1, sent: 7, received: 11), now: date(1))
        try await store.hide(flowID: "flow-unique-1", userID: 501, now: date(1))
        let data = try await store.encryptedArchive(using: key)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret-destination"))
        let restored = try ConnectionHistoryStore.restore(encryptedArchive: data, using: key)
        try await restored.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: 13, received: 17), now: date(2))
        let view = try await restored.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(view.hiddenTraffic, TrafficCounter(sent: 13, received: 17))
        XCTAssertTrue(view.connections.isEmpty)
        XCTAssertThrowsError(try ConnectionHistoryStore.restore(encryptedArchive: data, using: SymmetricKey(size: .bits256)))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["revision"] = 999
        let tampered = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try ConnectionHistoryStore.restore(encryptedArchive: tampered, using: key))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try await restored.saveEncrypted(to: url, using: key)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let loaded = try ConnectionHistoryStore.loadEncrypted(from: url, using: key)
        let loadedView = try await loaded.snapshot(viewerUID: 501, now: date(2))
        XCTAssertEqual(loadedView, view)
    }
    func testZeroTrafficAndLongRunningOpenReplayAndLateBuckets() async throws {
        let limits = HistoryLimits(
            closedDetailRetentionSeconds: 5,
            tiers: [TimelineTier(id: "short", intervalSeconds: 1, retentionSeconds: 5), TimelineTier(id: "long", intervalSeconds: 10, retentionSeconds: 100)])
        let store = try ConnectionHistoryStore(limits: limits)
        try await store.open(descriptor(), now: date(0))
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(1, at: 1, sent: 0, received: 0), now: date(1))
        let zero = try await store.snapshot(viewerUID: 501, now: date(10))
        XCTAssertTrue(zero.timeline.isEmpty)
        // The original active flow stays known even when its start is outside admission retention.
        try await store.open(descriptor(), now: date(10))
        // Delayed but sequence-ordered cumulative stats count overall while expired short bins stay gone.
        try await store.observe(flowID: "flow-unique-1", userID: 501, observation(2, at: 2, sent: 4, received: 6), now: date(10))
        let delayed = try await store.snapshot(viewerUID: 501, now: date(10))
        XCTAssertEqual(delayed.totalTraffic, TrafficCounter(sent: 4, received: 6))
        XCTAssertTrue(delayed.timeline.filter { $0.tierID == "short" }.isEmpty)
        XCTAssertEqual(delayed.timeline.filter { $0.tierID == "long" }.first?.traffic.sent, 4)
        try await store.hide(flowID: "flow-unique-1", userID: 501, now: date(10))
        try await store.open(descriptor(), now: date(20))
        let hidden = try await store.snapshot(viewerUID: 501, now: date(20))
        XCTAssertTrue(hidden.connections.isEmpty)
        XCTAssertEqual(hidden.hiddenConnections, 1)
    }
    func testInvalidDatesLimitsAndArchiveStateAreRejected() async throws {
        XCTAssertThrowsError(try ConnectionHistoryStore(limits: HistoryLimits(tiers: [TimelineTier(id: "bad", intervalSeconds: 0, retentionSeconds: 10)])))
        XCTAssertThrowsError(
            try ConnectionHistoryStore(
                limits: HistoryLimits(tiers: [
                    TimelineTier(id: "same", intervalSeconds: 1, retentionSeconds: 10), TimelineTier(id: "same", intervalSeconds: 2, retentionSeconds: 10)
                ])))
        let store = try ConnectionHistoryStore()
        do {
            try await store.open(descriptor(), now: Date(timeIntervalSince1970: .nan))
            XCTFail()
        } catch { XCTAssertEqual(error as? HistoryError, .invalidInput("Invalid timestamp")) }
        try await store.open(descriptor(), now: date(0))
        var state = await store.state
        state.salt = Data()
        XCTAssertThrowsError(try ConnectionHistoryStore(restoring: state))
        state = await store.state
        state.visible["spoofed-key"] = state.visible.removeValue(forKey: "501|flow-unique-1")
        XCTAssertThrowsError(try ConnectionHistoryStore(restoring: state))
    }
}

final class ArchiveEncodingTests: XCTestCase, @unchecked Sendable {
    /// The slice-by-slice encoder must write exactly what encoding the whole state at once writes, so archives stay byte-compatible.
    func testChunkedPlaintextMatchesTheWholeStateEncoder() async throws {
        let store = try ConnectionHistoryStore()
        let origin = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<120 {
            let flow = i % 7 == 0 ? "flow/\(i)\u{00e9}\"q\\" : "flow-\(i)"
            let at = origin.addingTimeInterval(Double(i))
            try await store.open(
                ConnectionDescriptor(
                    flowID: flow, userID: UInt32(500 + i % 3), processInstanceID: "p\(i)", executablePath: "/Applications/A \(i).app/x",
                    remoteAddress: "203.0.113.\(i)", remotePort: 443,
                    verifiedHostnames: ["h\(i).example"], startedAt: at, historicalVerdict: .allowed, historicalRuleID: "r"), now: at)
            try await store.observe(
                flowID: flow, userID: UInt32(500 + i % 3), TrafficObservation(sequence: 1, observedAt: at, sent: UInt64(i), received: UInt64(i * 3)), now: at)
            if i % 5 == 0 { try await store.hide(flowID: flow, userID: UInt32(500 + i % 3), now: at) }
        }
        let state = await store.state
        let whole = JSONEncoder()
        whole.outputFormatting = [.sortedKeys]
        whole.dateEncodingStrategy = .millisecondsSince1970
        XCTAssertEqual(try ConnectionHistoryStore.encodePlaintext(state), try whole.encode(state))
        // And the sealed archive restores to the same per-user views (the order of a dictionary keyed by UInt32 differs between instances).
        let key = SymmetricKey(size: .bits256)
        let restored = try ConnectionHistoryStore.restore(encryptedArchive: try await store.encryptedArchive(using: key), using: key)
        let now = origin.addingTimeInterval(200)
        for uid: UInt32 in 500...502 {
            let a = try await store.snapshot(viewerUID: uid, now: now)
            let b = try await restored.snapshot(viewerUID: uid, now: now)
            XCTAssertEqual(a.connections, b.connections)
            XCTAssertEqual(a.totalTraffic, b.totalTraffic)
            XCTAssertEqual(a.hiddenTraffic, b.hiddenTraffic)
            XCTAssertEqual(a.timeline, b.timeline)
            XCTAssertEqual(a.hiddenConnections, b.hiddenConnections)
            XCTAssertEqual(a.connectionsOpened, b.connectionsOpened)
            XCTAssertFalse(a.connections.isEmpty)
        }
    }

    func testUnchangedStateIsNotWrittenAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.enc")
        let key = SymmetricKey(size: .bits256)
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try ConnectionHistoryStore()
        try await store.open(
            ConnectionDescriptor(
                flowID: "f", userID: 501, processInstanceID: "p", executablePath: "/x", remoteAddress: "203.0.113.1", startedAt: at, historicalVerdict: .allowed
            ), now: at)
        try await store.saveEncrypted(to: url, using: key)
        let first = try Data(contentsOf: url)
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertEqual(try Data(contentsOf: url), first, "nothing happened, so the file stays as it is (a rewrite would use a new nonce)")
        try await store.observe(flowID: "f", userID: 501, TrafficObservation(sequence: 1, observedAt: at, sent: 1, received: 2), now: at)
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertNotEqual(try Data(contentsOf: url), first)
        // A removed file is written again, and so is a save with another key.
        let second = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        try await store.saveEncrypted(to: url, using: key)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let other = SymmetricKey(size: .bits256)
        try await store.saveEncrypted(to: url, using: other)
        XCTAssertNotEqual(try Data(contentsOf: url), second)
        _ = try ConnectionHistoryStore.restore(encryptedArchive: Data(contentsOf: url), using: other)
    }
}
