import XCTest
import Foundation
import Darwin
import NetworkExtension
import PortsTestSupport
import ProcessIdentityBoundary
@testable import FilterPlatform

/// The filter provider's behaviour when no policy decision arrives (DIP-PLAT-03, TST-PLAT-01). Every "no decision" case allows
/// today; the owner's fail-mode decision is still open, so these tests pin the current mode and name each case.
@available(macOS 15.4, *)
final class FilterDataProviderFailModeTests: XCTestCase {
    private var token = Data()
    override func setUpWithError() throws { token = try AuditProcessIdentity.currentProcessAuditToken() }

    private func socketFlow(id: UUID = UUID(), protocolNumber: Int32 = IPPROTO_TCP) -> StubSocketFlow {
        StubSocketFlow(id: id, token: token, protocolNumber: protocolNumber)
    }
    private func kind(_ verdict: NEFilterVerdict) -> String { VerdictKind.of(verdict)?.rawValue ?? "unknown" }

    /// What the provider did with one flow: the verdict `handleNewFlow` returned and how it resumed the flow afterwards.
    private struct Outcome: Equatable {
        let returned: String
        let resumed: String?
    }
    private struct Row {
        let id: String
        let situation: String
        let expected: Outcome
        let run: (FilterDataProviderFailModeTests) async throws -> Outcome
    }
    /// Starts a provider over `bridges`, runs `body`, and always stops the provider again.
    private func withProvider(
        _ bridges: [FakeDecisionBridge], started: Bool = true, _ body: (RecordingFilterProvider) async throws -> Outcome
    ) async throws -> Outcome {
        let provider = RecordingFilterProvider(bridges: bridges)
        if started { try await provider.startAndWaitForBridge() }
        let outcome: Outcome
        do { outcome = try await body(provider) } catch {
            await provider.stopAndWait()
            throw error
        }
        await provider.stopAndWait()
        return outcome
    }
    private func outcome(_ provider: RecordingFilterProvider, _ flow: NEFilterFlow, then act: () -> Void = {}) -> Outcome {
        let returned = provider.handleNewFlow(flow)
        provider.settle()
        act()
        provider.settle()
        return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
    }

    private func table() -> [Row] {
        [
            Row(id: "F01", situation: "no bridge connected (the service is not reachable)", expected: Outcome(returned: "allow", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge(startError: XPCBridgeError.notReady)]) { provider in
                    test.outcome(provider, test.socketFlow())
                }
            },
            Row(id: "F01", situation: "provider not started", expected: Outcome(returned: "allow", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge()], started: false) { provider in test.outcome(provider, test.socketFlow()) }
            },
            Row(id: "F01", situation: "provider stopped", expected: Outcome(returned: "allow", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge()]) { provider in
                    await provider.stopAndWait()
                    return test.outcome(provider, test.socketFlow())
                }
            },
            Row(id: "F02", situation: "flow is not a socket flow", expected: Outcome(returned: "allow", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge()]) { provider in test.outcome(provider, NEFilterFlow()) }
            },
            Row(id: "F03", situation: "256 flows are already held (the 257th)", expected: Outcome(returned: "allow", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge()]) { provider in
                    for number in 0..<256 {
                        let held = provider.handleNewFlow(test.socketFlow())
                        XCTAssertEqual(test.kind(held), "pause", "flow \(number + 1) is held")
                    }
                    XCTAssertEqual(provider.pendingCount, 256)
                    return test.outcome(provider, test.socketFlow())
                }
            },
            Row(id: "F05", situation: "flow without a valid envelope: the bridge completes allow", expected: Outcome(returned: "allow", resumed: nil)) {
                test in
                // The bridge refuses to build an envelope and completes allow before `decide` returns (see XPCDecisionBridgeFailOpenTests), so
                // `handleNewFlow` returns the allow itself (K33).
                try await test.withProvider([FakeDecisionBridge(answer: .immediately(XPCDecisionBridge.serviceUnavailableVerdict))]) { provider in
                    test.outcome(provider, StubSocketFlow(token: nil))
                }
            },
            Row(id: "F07", situation: "the bridge completes a held flow with its unavailable verdict", expected: Outcome(returned: "pause", resumed: "allow")) {
                test in
                let bridge = FakeDecisionBridge()
                return try await test.withProvider([bridge]) { provider in
                    let flow = test.socketFlow()
                    return test.outcome(provider, flow) { bridge.completion(for: flow.identifier)?(XPCDecisionBridge.serviceUnavailableVerdict) }
                }
            },
            Row(id: "F09", situation: "the running bridge loses its service while a flow is held", expected: Outcome(returned: "pause", resumed: "allow")) {
                test in
                let bridge = FakeDecisionBridge()
                return try await test.withProvider([bridge]) { provider in
                    test.outcome(provider, test.socketFlow()) { bridge.fail(XPCBridgeError.transportFailure) }
                }
            },
            Row(id: "F10", situation: "the provider stops while a flow is held", expected: Outcome(returned: "pause", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge()]) { provider in
                    let returned = provider.handleNewFlow(test.socketFlow())
                    provider.settle()
                    await provider.stopAndWait()
                    return Outcome(returned: test.kind(returned), resumed: provider.resumed.first.map { test.kind($0.verdict) })
                }
            },
            Row(id: "F12", situation: "the service denies the flow at once", expected: Outcome(returned: "drop", resumed: nil)) { test in
                try await test.withProvider([FakeDecisionBridge(answer: .immediately(.deny))]) { provider in
                    test.outcome(provider, test.socketFlow())
                }
            }
        ]
    }

    /// Pins invariants.md F01, F02, F03, F05, F07, F09, F10, F12 and X37: the provider's verdict and later resume for each case.
    func testEveryNoDecisionCaseHasTodaysFailMode() async throws {
        for row in table() {
            let observed = try await row.run(self)
            XCTAssertEqual(observed, row.expected, "\(row.id) \(row.situation)")
        }
    }

    /// Pins invariants.md F03: the 256 held flows are not resumed by the 257th, and a slot frees when one is answered.
    func testAFreedSlotIsUsedByTheNextFlow() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        var first: StubSocketFlow?
        for number in 0..<256 {
            let flow = socketFlow()
            if number == 0 { first = flow }
            XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        }
        provider.settle()
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "allow", "the 257th flow gets no decision")
        bridge.completion(for: try XCTUnwrap(first).identifier)?(.allow)
        provider.settle()
        XCTAssertEqual(provider.pendingCount, 255)
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "pause", "a freed slot is used again")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F10: stopping cancels every pending request and timer and resumes nothing.
    func testStopCancelsEveryPendingFlowAndResumesNone() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flows = [socketFlow(), socketFlow()]
        for flow in flows { XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause") }
        provider.settle()
        XCTAssertEqual(provider.pendingCount, 2)
        await provider.stopAndWait()
        XCTAssertEqual(provider.pendingCount, 0)
        XCTAssertTrue(provider.resumed.isEmpty, "the framework owns held flows after teardown")
        XCTAssertEqual(Set(bridge.cancelled), Set(flows.map(\.identifier)))
        XCTAssertEqual(bridge.cancelled.count, 2)
        XCTAssertEqual(bridge.stopCount, 1)
        bridge.completion(for: flows[0].identifier)?(.deny)  // a late answer after the stop
        provider.settle()
        XCTAssertTrue(provider.resumed.isEmpty)
    }

    /// Pins invariants.md F11: a duplicate or late answer resumes the flow once and changes nothing.
    func testALateOrDuplicateAnswerResumesTheFlowOnce() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flow = socketFlow()
        XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        provider.settle()
        let answer = try XCTUnwrap(bridge.completion(for: flow.identifier))
        answer(.allow)
        answer(.deny)
        provider.settle()
        XCTAssertEqual(provider.resumed.map { kind($0.verdict) }, ["allow"])
        XCTAssertTrue(bridge.reports.isEmpty, "the ignored deny is not reported either")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F12: a denied flow is dropped and reported once as closed with no traffic, whether the deny comes while
    /// the flow is held or before `handleNewFlow` returns (K33).
    func testADeniedFlowIsDroppedAndReportedOnceAsClosedWithNoTraffic() async throws {
        let held = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [held])
        try await provider.startAndWaitForBridge()
        let flow = socketFlow()
        XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        provider.settle()
        held.completion(for: flow.identifier)?(.deny)
        provider.settle()
        XCTAssertEqual(provider.resumed.map { kind($0.verdict) }, ["drop"])
        XCTAssertEqual(provider.resumed.first?.flowID, flow.identifier)
        XCTAssertEqual(held.reports, [FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .deny, sent: 0, received: 0, closed: true)])
        await provider.stopAndWait()

        let atOnce = FakeDecisionBridge(answer: .immediately(.deny))
        let second = RecordingFilterProvider(bridges: [atOnce])
        try await second.startAndWaitForBridge()
        let denied = socketFlow()
        XCTAssertEqual(kind(second.handleNewFlow(denied)), "drop")
        second.settle()
        XCTAssertTrue(second.resumed.isEmpty, "a flow that was never paused is not resumed")
        XCTAssertEqual(atOnce.reports, [FakeDecisionBridge.Report(flowID: denied.identifier, disposition: .deny, sent: 0, received: 0, closed: true)])
        await second.stopAndWait()
    }

    /// Pins invariants.md F09: while the service is unreachable flows pass at once, and the provider tries again after 2 seconds.
    func testAnUnreachableServiceIsRetriedAfterTwoSecondsAndFlowsPassMeanwhile() async throws {
        let unreachable = FakeDecisionBridge(startError: XPCBridgeError.notReady)
        let reachable = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [unreachable, reachable], clock: clock)
        try await provider.startAndWaitForBridge()
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "allow")
        XCTAssertEqual(provider.makeCount, 2)
        await clock.waitForSleepers(1)
        clock.advance(by: 1)
        XCTAssertEqual(clock.sleeperCount, 1, "the retry is still waiting after one second")
        XCTAssertEqual(provider.makeCount, 2, "no new attempt before the 2 second delay")
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "allow")
        clock.advance(by: 1)
        await provider.waitUntil("second attempt") { provider.makeCount >= 3 }
        provider.settle()
        XCTAssertEqual(reachable.startCount, 1)
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "pause", "once connected, flows are held for a decision")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F09, K21 and X39: a bridge that failed before its handler was set is dropped and replaced after 2 seconds.
    func testABridgeThatFailedBeforeItsHandlerWasSetIsReplaced() async throws {
        let failed = FakeDecisionBridge(failAtOnce: XPCBridgeError.transportFailure)
        let replacement = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [failed, replacement], clock: clock)
        try await provider.startAndWaitForBridge()
        provider.settle()
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "allow", "the dead bridge is dropped, so flows pass instead of being held")
        await clock.waitForSleepers(1)
        clock.advance(by: 2)
        await provider.waitUntil("reconnect") { replacement.startCount == 1 }
        provider.settle()
        XCTAssertEqual(kind(provider.handleNewFlow(socketFlow())), "pause")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F08 and X36: the provider's own backstop allows a held UDP flow after 8 seconds and cancels the request.
    func testTheProviderAllowsAHeldUDPFlowAfterEightSeconds() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        try await provider.startAndWaitForBridge()
        let flow = socketFlow(protocolNumber: IPPROTO_UDP)
        XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 7.5)
        provider.settle()
        XCTAssertEqual(clock.sleeperCount, 1, "the backstop is still waiting at 7.5 seconds")
        XCTAssertTrue(provider.resumed.isEmpty, "still held at 7.5 seconds")
        clock.advance(by: 0.5)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        XCTAssertEqual(provider.resumed.map { kind($0.verdict) }, ["allow"])
        XCTAssertEqual(bridge.cancelled, [flow.identifier])
        await provider.stopAndWait()
    }

    /// Pins invariants.md K33 (BUG-PLAT-05): a flow decided at once is allowed by `handleNewFlow` itself and never resumed later.
    func testAFlowDecidedAtOnceIsNotResumedAfterHandleNewFlowReturnsPause() async throws {
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(answer: .immediately(.allow))])
        try await provider.startAndWaitForBridge()
        let returned = kind(provider.handleNewFlow(socketFlow()))
        provider.settle()
        XCTAssertEqual(returned, "allow")
        XCTAssertEqual(provider.resumed.count, 0)
        XCTAssertEqual(provider.pendingCount, 0, "nothing is left held")
        await provider.stopAndWait()
    }

    /// Pins invariants.md K33 (BUG-PLAT-05) and F09: a service lost while `handleNewFlow` is still deciding lets the flow through
    /// from `handleNewFlow`; the provider's fail-open sweep does not resume a flow that was never paused.
    func testAServiceLostBeforeHandleNewFlowReturnsAllowsTheFlowWithoutAResume() async throws {
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(answer: .loseService(XPCBridgeError.transportFailure))])
        try await provider.startAndWaitForBridge()
        let returned = kind(provider.handleNewFlow(socketFlow()))
        provider.settle()
        XCTAssertEqual(returned, "allow")
        XCTAssertEqual(provider.resumed.count, 0)
        XCTAssertEqual(provider.pendingCount, 0)
        await provider.stopAndWait()
    }
}
