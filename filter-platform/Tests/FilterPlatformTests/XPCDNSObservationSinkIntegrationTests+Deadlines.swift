import DNSResolver
import Foundation
import PolicyCore
import PolicyService
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import DNSProxyCore
@testable import FilterPlatform

/// The DNS proxy's provider-role deadlines and payload caps with the defaults (X40), against a scripted service.
extension XPCDNSObservationSinkIntegrationTests {
    private func pin() throws -> PeerCodePin {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        return try PeerCodePin.codeDirectoryHash(#require(identity.codeDirectoryHash))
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

    /// Pins invariants.md X40: an observation whose envelope exceeds 262,144 bytes is dropped without a call.
    @Test("an observation over the cap is dropped without a call")
    func anObservationOverTheCapIsDroppedWithoutACall() async throws {
        let service = ScriptedProviderService()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: ManualClock())
        defer { sink.invalidate() }
        let small = await sink.record(try observation(responseBytes: 100))
        #expect(small)
        #expect(service.observations.count == 1)
        let huge = await sink.record(try observation(responseBytes: 200_000))
        #expect(!huge)
        #expect(service.observations.count == 1, "nothing was sent")
        #expect(try #require(service.observations.first).count <= 262_144)
    }

    /// A program asks for the IPv4 and the IPv6 address of a name at once. While the first of them made the connection to a service that had just
    /// started, the others were dropped, and the connection to their address came without a name.
    @Test("requests that come while the connection is made go out after it")
    func requestsThatComeWhileTheConnectionIsMadeGoOutAfterIt() async throws {
        let service = ScriptedProviderService()
        defer { service.invalidate() }
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: ManualClock())
        defer { sink.invalidate() }
        let lookup = try observation(responseBytes: 100)
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { await sink.record(lookup) } }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(accepted == 8)
        #expect(service.observations.count == 8)
    }
    @Test("requests that wait for a connection end with it", arguments: [true, false])
    func requestsThatWaitForAConnectionEndWithIt(isInvalidated: Bool) async throws {
        let service = ScriptedProviderService(ready: nil)
        defer { service.invalidate() }
        let clock = ManualClock()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: clock)
        defer { sink.invalidate() }
        let lookup = try observation(responseBytes: 100)
        let requests = (0..<4).map { _ in Task { await sink.record(lookup) } }
        await clock.waitForSleepers(1)
        if isInvalidated { sink.invalidate() }
        let time = Task {
            while !Task.isCancelled {
                clock.advance(by: 0.2)
                await Task.yield()
            }
        }
        for request in requests { #expect(await request.value == false) }
        time.cancel()
        #expect(service.observations.isEmpty)
    }

    /// Pins invariants.md X40: the stored settings may be as large as the service lets the whole settings object be, 262,144 bytes. A smaller
    /// limit here would let the service keep settings the proxy then never gets.
    @Test("stored settings are accepted up to the size the service stores and refused above")
    func storedSettingsAreCappedAtTheSizeTheServiceStores() async throws {
        let service = ScriptedProviderService()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: ManualClock())
        defer { sink.invalidate() }
        service.settings = .reply(settingsJSON(totalBytes: 262_144), nil)
        let accepted = try await sink.storedProxySettings()
        #expect(accepted["pad"] as? String == String(repeating: "a", count: 262_144 - 10))
        service.settings = .reply(settingsJSON(totalBytes: 262_145), nil)
        await #expect(throws: DNSProxyError.serviceUnavailable, "an oversized reply must be refused") { _ = try await sink.storedProxySettings() }
    }

    /// Pins invariants.md X40: a silent service ends the settings call after the profile timeout of one second, not the 0.2 s one.
    @Test("a silent service ends the settings call after about a second")
    func silentServiceEndsTheSettingsCallAfterAboutASecond() async throws {
        let service = ScriptedProviderService()
        service.settings = .silent
        let clock = ManualClock()
        let sink = XPCDNSObservationSink(endpoint: service.endpoint, daemonPin: try pin(), clock: clock)
        defer { sink.invalidate() }
        let call = Task { try await sink.storedProxySettings() }
        await until("the settings request reaches the silent service") { service.heldCount == 1 }
        await clock.waitForSleepers(1)  // the settings call's deadline; the handshake was answered
        clock.advance(by: 0.99)
        #expect(clock.sleeperCount == 1, "still waiting just before the second")
        clock.advance(by: 0.02)
        await #expect(throws: DNSProxyError.serviceUnavailable, "a silent service must not produce settings") { _ = try await call.value }
    }
}
