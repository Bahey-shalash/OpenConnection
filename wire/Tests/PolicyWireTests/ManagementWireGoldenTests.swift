import XCTest
import Foundation
import PolicyCore
import PolicyWireTestSupport
import PolicyWire

/// Golden payloads of the prompt cancellation, subscription and filter verification RPCs (`ManagementWire.swift`).
final class ManagementWireGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "ManagementWire"

    @discardableResult
    private func assertGolden<T: Codable>(_ value: T, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try GoldenFile.assertCodable(
            value, topic, name + ".json", encoder: WireCoding.encoder, decoder: WireCoding.decoder, file: file, line: line)
    }

    /// Pins invariants.md X10 (prompt cancellation payloads).
    func testPromptCancellation() throws {
        try assertGolden(PromptCancelRequest(token: F.token, includeOtherTerminatedOfSameExecutable: true), "PromptCancelRequest")
        try assertGolden(PromptCancelResult(cancelled: [F.token, F.otherToken]), "PromptCancelResult")
    }

    /// Pins invariants.md X10 (every subscription request and reply, ISO 8601 dates).
    func testSubscriptions() throws {
        try assertGolden(F.descriptor, "SubscriptionDescriptor")
        let info = try assertGolden([F.subscriptionInfo], "SubscriptionInfoList")
        XCTAssertTrue(info.contains(#""lastSuccess":"\#(F.isoDate)""#))
        try assertGolden(SubscriptionRemoval(id: "list-1", deleteRules: true), "SubscriptionRemoval")
        try assertGolden(SubscriptionActivation(id: "list-1", active: false), "SubscriptionActivation")
        try assertGolden(SubscriptionScheduleChange(id: "list-1", updateIntervalSeconds: 3600), "SubscriptionScheduleChange")
        try assertGolden(SubscriptionUpdateRequest(id: "list-1", force: false), "SubscriptionUpdateRequest")
        try assertGolden(
            SubscriptionUpdateResult(info: F.subscriptionInfo, outcome: .updated, detail: "3 rules", applied: true, revision: 5, applyError: nil),
            "SubscriptionUpdateResult")
    }

    /// Pins invariants.md X10 (filter verification status).
    func testFilterVerification() throws {
        let status = FilterVerificationStatus(
            enabled: true, reportsChecked: 4, mismatchCount: 1,
            recent: [FilterMismatch(flowID: F.flowUUID.uuidString, kind: .allowedWithoutAllowDecision, decided: nil, reported: .allow, at: F.date)])
        try assertGolden(status, "FilterVerificationStatus")
        // With the filter's availability totals (added 29 October 2026); without them the key is left out, as in the file above.
        var reported = status
        reported.availability = FilterAvailabilityTotals(failMode: .denyAll, withoutDecision: 12, overloaded: 7, denied: 9, lastReportAt: F.date)
        try assertGolden(reported, "FilterVerificationStatusWithAvailability")
    }
}
