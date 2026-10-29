import XCTest
import Foundation
import PolicyCore
import PortsTestSupport
import PolicyService
import ProcessIdentityBoundary
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

/// The DNS proxy's provider-role deadlines and payload caps with the defaults (X40), against a scripted service.
final class XPCDNSObservationSinkDeadlineTests: XCTestCase {
    private func pin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try PeerCodePin.codeDirectoryHash(XCTUnwrap(identity.codeDirectoryHash))
    }
    private func observation(responseBytes: Int) throws -> DNSExchangeObservation {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let query = DNS.query("cap.example")
        return DNSExchangeObservation(appAuditToken: token, query: query, response: Data(repeating: 0x41, count: responseBytes), resolver: testResolver)
    }
    private func settingsJSON(totalBytes: Int) -> Data {
        let overhead = Data(#"{"pad":""}"#.utf8).count
        return Data((#"{"pad":""# + String(repeating: "a", count: totalBytes - overhead) + #""}"#).utf8)
    }

    /// Pins invariants.md X40: the defaults are a 0.2 s call deadline, a 2 s reconnect pause and a 1 s floor for the profile poll.
    func testDefaultDeadlines() throws {
        let service = ScriptedProviderService()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin())
        defer { sink.invalidate() }
        let values = Dictionary(uniqueKeysWithValues: Mirror(reflecting: sink).children.compactMap { child in child.label.map { ($0, child.value) } })
        XCTAssertEqual(values["requestTimeout"] as? TimeInterval, 0.2)
        XCTAssertEqual(values["retryInterval"] as? TimeInterval, 2)
        XCTAssertEqual(sink.profileTimeout, 1, "at least one second for the profile and settings calls")
        XCTAssertEqual(DNSLogBatch.maximumEntries, 256)
    }

    /// Pins invariants.md X40: an observation whose envelope exceeds 262,144 bytes is dropped without a call.
    func testAnObservationOverTheCapIsDroppedWithoutACall() async throws {
        let service = ScriptedProviderService()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), requestTimeout: 2)
        defer { sink.invalidate() }
        let small = await sink.record(try observation(responseBytes: 100))
        XCTAssertTrue(small)
        XCTAssertEqual(service.observations.count, 1)
        let huge = await sink.record(try observation(responseBytes: 200_000))
        XCTAssertFalse(huge)
        XCTAssertEqual(service.observations.count, 1, "nothing was sent")
        XCTAssertLessThanOrEqual(try XCTUnwrap(service.observations.first).count, 262_144)
    }

    /// Pins invariants.md X40: the stored settings are accepted up to 65,536 bytes and refused above.
    func testStoredSettingsAreCappedAt65536Bytes() async throws {
        let service = ScriptedProviderService()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), requestTimeout: 2)
        defer { sink.invalidate() }
        service.settings = .reply(settingsJSON(totalBytes: 65_536), nil)
        let accepted = try await sink.storedProxySettings()
        XCTAssertEqual(accepted["pad"] as? String, String(repeating: "a", count: 65_536 - 10))
        service.settings = .reply(settingsJSON(totalBytes: 65_537), nil)
        do {
            _ = try await sink.storedProxySettings()
            XCTFail("an oversized reply must be refused")
        } catch { XCTAssertEqual(error as? DNSProxyError, .serviceUnavailable) }
    }

    /// Pins invariants.md X40: a silent service ends the settings call after the profile timeout of one second, not the 0.2 s one.
    func testASilentServiceEndsTheSettingsCallAfterAboutASecond() async throws {
        let service = ScriptedProviderService()
        service.settings = .silent
        let clock = ManualClock()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: clock)
        defer { sink.invalidate() }
        let call = Task { try await sink.storedProxySettings() }
        await until("the settings request reaches the silent service") { service.heldCount == 1 }
        await clock.waitForSleepers(1)  // the settings call's deadline; the handshake was answered
        clock.advance(by: 0.99)
        XCTAssertEqual(clock.sleeperCount, 1, "still waiting just before the second")
        clock.advance(by: 0.02)
        do {
            _ = try await call.value
            XCTFail("a silent service must not produce settings")
        } catch { XCTAssertEqual(error as? DNSProxyError, .serviceUnavailable) }
    }
}
