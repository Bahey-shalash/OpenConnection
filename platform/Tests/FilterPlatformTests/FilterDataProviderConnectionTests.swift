import XCTest
import Foundation
import Darwin
import NetworkExtension
import PortsTestSupport
import ProcessIdentityBoundary
@testable import FilterPlatform

/// An OS report that answers from stored values, so `handle(_:)` can be driven without the NetworkExtension framework.
@available(macOS 15.4, *)
final class StubFilterReport: NEFilterReport, @unchecked Sendable {
    private let reportedFlow: NEFilterFlow?
    private let reportedAction: NEFilterAction
    private let reportedEvent: NEFilterReport.Event
    private let inbound: Int
    private let outbound: Int
    init(flow: NEFilterFlow?, action: NEFilterAction, event: NEFilterReport.Event, inbound: Int = 0, outbound: Int = 0) {
        reportedFlow = flow
        reportedAction = action
        reportedEvent = event
        self.inbound = inbound
        self.outbound = outbound
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("not decoded in tests") }
    override var flow: NEFilterFlow? { reportedFlow }
    override var action: NEFilterAction { reportedAction }
    override var event: NEFilterReport.Event { reportedEvent }
    override var bytesInboundCount: Int { inbound }
    override var bytesOutboundCount: Int { outbound }
}

/// The provider's connection to the service and its flow timers (SRP-PLAT-01): the reconnect back-off, the TCP backstop and the
/// forwarding of the OS reports. Written against the provider before its split, so the split keeps them.
@available(macOS 15.4, *)
final class FilterDataProviderConnectionTests: XCTestCase {
    private var token = Data()
    override func setUpWithError() throws { token = try AuditProcessIdentity.currentProcessAuditToken() }
    private func kind(_ verdict: NEFilterVerdict) -> String { VerdictKind.of(verdict)?.rawValue ?? "unknown" }

    /// Moves the clock to just before `delay` and then to it, and checks that one connection attempt comes exactly at the end.
    private func expectAttempt(after delay: TimeInterval, _ provider: RecordingFilterProvider, _ clock: ManualClock) async {
        let attempts = provider.makeCount
        await clock.waitForSleepers(1)
        clock.advance(by: delay - 0.5)
        provider.settle()
        XCTAssertEqual(clock.sleeperCount, 1, "the retry still waits \(delay - 0.5) s in")
        XCTAssertEqual(provider.makeCount, attempts, "no attempt before \(delay) s")
        clock.advance(by: 0.5)
        await provider.waitUntil("an attempt after \(delay) s") { provider.makeCount == attempts + 1 }
        provider.settle()
    }

    /// The pause between attempts to reach an unreachable service doubles from 2 s and stays at 30 s.
    func testTheReconnectDelayDoublesFromTwoSecondsUpToThirty() async throws {
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], clock: clock)
        try await provider.startAndWaitForBridge()
        for delay in [2.0, 4, 8, 16, 30, 30] { await expectAttempt(after: delay, provider, clock) }
        await provider.stopAndWait()
    }

    /// A bridge that connects resets the delay: when it later loses its service, the next attempt comes after 2 s again.
    func testAConnectedBridgeResetsTheReconnectDelay() async throws {
        let clock = ManualClock()
        let connected = FakeDecisionBridge()
        let replacement = FakeDecisionBridge()
        let unreachable = [FakeDecisionBridge(startError: XPCBridgeError.notReady), FakeDecisionBridge(startError: XPCBridgeError.notReady)]
        let provider = RecordingFilterProvider(bridges: unreachable + [connected, replacement], clock: clock)
        try await provider.startAndWaitForBridge()
        await expectAttempt(after: 2, provider, clock)
        await expectAttempt(after: 4, provider, clock)
        XCTAssertEqual(connected.startCount, 1)
        XCTAssertEqual(kind(provider.handleNewFlow(StubSocketFlow(token: token))), "pause", "the connected bridge holds flows")
        connected.fail(XPCBridgeError.transportFailure)
        provider.settle()
        await expectAttempt(after: 2, provider, clock)
        XCTAssertEqual(replacement.startCount, 1)
        await provider.stopAndWait()
    }

    /// The provider's own backstop allows a held TCP flow after 30 seconds, not before, and cancels its request.
    func testTheProviderAllowsAHeldTCPFlowAfterThirtySeconds() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        try await provider.startAndWaitForBridge()
        let flow = StubSocketFlow(token: token, protocolNumber: IPPROTO_TCP)
        XCTAssertEqual(kind(provider.handleNewFlow(flow)), "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 29.5)
        provider.settle()
        XCTAssertTrue(provider.resumed.isEmpty, "still held at 29.5 seconds")
        XCTAssertTrue(bridge.cancelled.isEmpty)
        clock.advance(by: 0.5)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        XCTAssertEqual(provider.resumed.map { kind($0.verdict) }, ["allow"])
        XCTAssertEqual(bridge.cancelled, [flow.identifier])
        await provider.stopAndWait()
    }

    /// Statistics and close reports of allowed and dropped flows reach the bridge with the OS counters; other events and actions,
    /// and every report after a stop, do not.
    func testOnlyStatisticsAndCloseReportsOfAllowedOrDroppedFlowsReachTheBridge() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flow = StubSocketFlow(token: token)
        let reports = [
            StubFilterReport(flow: flow, action: .allow, event: .statistics, inbound: 10, outbound: 20),
            StubFilterReport(flow: flow, action: .drop, event: .flowClosed, inbound: 1, outbound: 2),
            StubFilterReport(flow: flow, action: .allow, event: .newFlow, inbound: 5, outbound: 5),
            StubFilterReport(flow: flow, action: .allow, event: .dataDecision, inbound: 5, outbound: 5),
            StubFilterReport(flow: flow, action: .filterData, event: .statistics, inbound: 5, outbound: 5),
            StubFilterReport(flow: nil, action: .allow, event: .statistics, inbound: 5, outbound: 5)
        ]
        for report in reports { provider.handle(report) }
        provider.settle()
        XCTAssertEqual(
            bridge.reports,
            [
                FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .allow, sent: 20, received: 10, closed: false),
                FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .deny, sent: 2, received: 1, closed: true)
            ])
        await provider.stopAndWait()
        provider.handle(StubFilterReport(flow: flow, action: .allow, event: .statistics, inbound: 30, outbound: 40))
        provider.settle()
        XCTAssertEqual(bridge.reports.count, 2, "nothing is forwarded after a stop")
    }
}
