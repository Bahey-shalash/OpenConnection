import Testing
import Foundation
import PolicyCore
import PolicyWireTestSupport
import SharedTestSupport
import PolicyWire

/// Golden payloads of the prompt cancellation, subscription and filter verification RPCs (`ManagementWire.swift`).
struct ManagementWireGoldenTests {
    private typealias F = WireGoldenFixtures
    private let topic = "ManagementWire"

    @discardableResult
    private func expectGolden<T: Codable>(_ value: T, _ name: String, filePath: String = #filePath, sourceLocation: SourceLocation = #_sourceLocation) throws
        -> String
    {
        try GoldenFile.expectCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, filePath: filePath, sourceLocation: sourceLocation)
    }

    /// Pins invariants.md X10 (prompt cancellation payloads).
    @Test("the prompt cancellation payloads match their goldens")
    func promptCancellation() throws {
        try expectGolden(PromptCancelRequest(token: F.token, includeOtherTerminatedOfSameExecutable: true), "PromptCancelRequest")
        try expectGolden(PromptCancelResult(cancelled: [F.token, F.otherToken]), "PromptCancelResult")
    }

    /// Pins invariants.md X10 (every subscription request and reply, ISO 8601 dates).
    @Test("the subscription payloads match their goldens")
    func subscriptions() throws {
        try expectGolden(F.descriptor, "SubscriptionDescriptor")
        let info = try expectGolden([F.subscriptionInfo], "SubscriptionInfoList")
        #expect(info.contains(#""lastSuccess":"\#(F.isoDate)""#))
        try expectGolden(SubscriptionRemoval(id: "list-1", deleteRules: true), "SubscriptionRemoval")
        try expectGolden(SubscriptionActivation(id: "list-1", active: false), "SubscriptionActivation")
        try expectGolden(SubscriptionScheduleChange(id: "list-1", updateIntervalSeconds: 3600), "SubscriptionScheduleChange")
        try expectGolden(SubscriptionUpdateRequest(id: "list-1", force: false), "SubscriptionUpdateRequest")
        try expectGolden(
            SubscriptionUpdateResult(info: F.subscriptionInfo, outcome: .updated, detail: "3 rules", applied: true, revision: 5, applyError: nil),
            "SubscriptionUpdateResult")
    }

    /// Pins invariants.md X10 (filter verification status).
    @Test("the filter verification status matches its goldens")
    func filterVerification() throws {
        let status = FilterVerificationStatus(
            enabled: true, reportsChecked: 4, mismatchCount: 1,
            recent: [FilterMismatch(flowID: F.flowUUID.uuidString, kind: .allowedWithoutAllowDecision, decided: nil, reported: .allow, at: F.date)])
        try expectGolden(status, "FilterVerificationStatus")
        // With the filter's availability totals (added 29 October 2026); without them the key is left out, as in the file above.
        var reported = status
        reported.availability = FilterAvailabilityTotals(failMode: .denyAll, withoutDecision: 12, overloaded: 7, denied: 9, lastReportAt: F.date)
        try expectGolden(reported, "FilterVerificationStatusWithAvailability")
        var connected = status
        connected.filterConnected = true
        connected.dnsProxyConnected = false
        try expectGolden(connected, "FilterVerificationStatusWithConnections")
        var running = connected
        running.dnsProxyConnected = true
        running.dnsProxySettingsFingerprint = "0f1e2d"
        try expectGolden(running, "FilterVerificationStatusWithDNSSettings")
    }
}
