import XCTest
import Foundation
import PolicyCore
@testable import PolicyService
import PolicyWire

/// The fail-mode setting on its way from the settings to the filter (owner decision 1, DIP-PLAT-03): the agent's `updateSettings`
/// stores it, only a writer may change it, the provider role's `filterAvailability` serves it, and the filter's counts of flows
/// without a decision reach the filter verification status.
final class FilterFailModeTests: XCTestCase, @unchecked Sendable {
    private func settings(_ mode: String) throws -> Data {
        let json = #"{"schema":1,"settings":{"general":{"filterFailMode":"\#(mode)"}}}"#
        return try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(json.utf8)))
    }
    private func availability(_ h: ServiceHarness, _ provider: NSXPCConnection, _ report: FilterAvailabilityReport) async throws -> FilterAvailabilityReply {
        let payload = try WireCoding.encoder.encode(report)
        let data = try await h.providerCall(provider) { $0.filterAvailability(payload: payload, withReply: $1) }
        return try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: data)
    }

    func testTheModeAWriterSavesReachesTheFilterAndItsCountsReachTheStatus() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let before = try await availability(h, provider, FilterAvailabilityReport())
        XCTAssertEqual(before.failMode, .allow, "no stored setting is allow")
        let change = try settings("denyAll")
        _ = try await h.agentCall(agent) { $0.updateSettings(payload: change, withReply: $1) }
        let after = try await availability(h, provider, FilterAvailabilityReport(withoutDecision: 3, overloaded: 2, denied: 1))
        XCTAssertEqual(after.failMode, .denyAll)
        _ = try await availability(h, provider, FilterAvailabilityReport(withoutDecision: 4, overloaded: 1, denied: 4))
        let status = try await h.agentDecode(FilterVerificationStatus.self, agent) { $0.filterVerification(withReply: $1) }
        let totals = try XCTUnwrap(status.availability)
        XCTAssertEqual(totals.failMode, .denyAll)
        XCTAssertEqual([totals.withoutDecision, totals.overloaded, totals.denied], [7, 3, 5], "reports add up, overload counted on its own")
        XCTAssertNotNil(totals.lastReportAt)
        XCTAssertFalse(status.enabled, "the counts are kept with checking off")
    }

    /// Changing the mode is `AgentOperation.updateSettings`, a writer's call; the provider role can only read it.
    func testOnlyAWriterChangesTheMode() async throws {
        XCTAssertEqual(AgentOperation.updateSettings.authority, OperationAuthority(.writer, origin: .always))
        XCTAssertEqual(ProviderOperation.filterAvailability.authority, OperationAuthority(.boundConnection))
        let h = try await ServiceHarness.make(writers: [geteuid() &+ 1])
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let provider = h.connectProvider()
        let change = try settings("denyAll")
        do {
            _ = try await h.agentCall(agent) { $0.updateSettings(payload: change, withReply: $1) }
            XCTFail("a user who is not a writer changed the fail mode")
        } catch let error as ServiceReplyError { XCTAssertEqual(error, .unauthorized) }
        let reply = try await availability(h, provider, FilterAvailabilityReport())
        XCTAssertEqual(reply.failMode, .allow)
    }

    func testAMalformedReportIsRefused() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        do {
            _ = try await h.providerCall(provider) { $0.filterAvailability(payload: Data("nonsense".utf8), withReply: $1) }
            XCTFail("a malformed report was accepted")
        } catch {}
        let status = h.configuration.filterVerifier.status()
        XCTAssertNil(status.availability, "nothing was recorded")
    }
}
