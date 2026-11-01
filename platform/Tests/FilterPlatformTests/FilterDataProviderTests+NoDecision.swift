import Darwin
import Foundation
import NetworkExtension
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The filter provider's behaviour when no policy decision arrives (DIP-PLAT-03, TST-PLAT-01). Every "no decision" case allows
/// today (the default fail mode): this is the wave 2 decision table, one named case per row, and the tests that pin its neighbours.
extension FilterDataProviderTests {
    /// One row of the table: the situation, the invariant it pins, and what the provider does with a flow in it today.
    enum NoDecisionCase: Sendable, CustomTestStringConvertible {
        case noBridgeConnected, providerNotStarted, providerStopped, notASocketFlow, the257thFlow, flowWithoutEnvelope
        case bridgeCompletesUnavailable, runningBridgeLosesItsService, providerStopsWhileHeld, serviceDeniesAtOnce

        var id: String {
            switch self {
            case .noBridgeConnected, .providerNotStarted, .providerStopped: "F01"
            case .notASocketFlow: "F02"
            case .the257thFlow: "F03"
            case .flowWithoutEnvelope: "F05"
            case .bridgeCompletesUnavailable: "F07"
            case .runningBridgeLosesItsService: "F09"
            case .providerStopsWhileHeld: "F10"
            case .serviceDeniesAtOnce: "F12"
            }
        }
        var situation: String {
            switch self {
            case .noBridgeConnected: "no bridge connected (the service is not reachable)"
            case .providerNotStarted: "provider not started"
            case .providerStopped: "provider stopped"
            case .notASocketFlow: "flow is not a socket flow"
            case .the257thFlow: "256 flows are already held (the 257th)"
            case .flowWithoutEnvelope: "flow without a valid envelope: the bridge completes allow"
            case .bridgeCompletesUnavailable: "the bridge completes a held flow with its unavailable verdict"
            case .runningBridgeLosesItsService: "the running bridge loses its service while a flow is held"
            case .providerStopsWhileHeld: "the provider stops while a flow is held"
            case .serviceDeniesAtOnce: "the service denies the flow at once"
            }
        }
        /// What `handleNewFlow` returns and how the provider resumes the flow afterwards.
        var expected: Outcome {
            switch self {
            case .noBridgeConnected, .providerNotStarted, .providerStopped, .notASocketFlow, .the257thFlow, .flowWithoutEnvelope:
                Outcome(returned: "allow", resumed: nil)
            case .bridgeCompletesUnavailable, .runningBridgeLosesItsService: Outcome(returned: "pause", resumed: "allow")
            case .providerStopsWhileHeld: Outcome(returned: "pause", resumed: nil)
            case .serviceDeniesAtOnce: Outcome(returned: "drop", resumed: nil)
            }
        }
        var testDescription: String { "\(id) \(situation)" }
    }

    /// Runs one row of the table against a provider over fake bridges.
    func outcome(of row: NoDecisionCase) async throws -> Outcome {
        switch row {
        case .noBridgeConnected:
            return try await withProvider([FakeDecisionBridge(startError: XPCBridgeError.notReady)]) { provider in
                outcome(provider, socketFlow())
            }
        case .providerNotStarted:
            return try await withProvider([FakeDecisionBridge()], started: false) { provider in outcome(provider, socketFlow()) }
        case .providerStopped:
            return try await withProvider([FakeDecisionBridge()]) { provider in
                await provider.stopAndWait()
                return outcome(provider, socketFlow())
            }
        case .notASocketFlow:
            return try await withProvider([FakeDecisionBridge()]) { provider in outcome(provider, NEFilterFlow()) }
        case .the257thFlow:
            return try await withProvider([FakeDecisionBridge()]) { provider in
                for number in 0..<256 {
                    let held = provider.handleNewFlow(socketFlow())
                    #expect(kind(held) == "pause", "flow \(number + 1) is held")
                }
                #expect(provider.pendingCount == 256)
                return outcome(provider, socketFlow())
            }
        case .flowWithoutEnvelope:
            // The bridge refuses to build an envelope and completes allow before `decide` returns (see XPCDecisionBridgeIntegrationTests+FailOpen),
            // so `handleNewFlow` returns the allow itself (K33).
            let bridge = FakeDecisionBridge(answer: .immediately(XPCDecisionBridge.serviceUnavailableVerdict))
            return try await withProvider([bridge]) { provider in outcome(provider, StubSocketFlow(token: nil)) }
        case .bridgeCompletesUnavailable:
            let bridge = FakeDecisionBridge()
            return try await withProvider([bridge]) { provider in
                let flow = socketFlow()
                return outcome(provider, flow) { bridge.completion(for: flow.identifier)?(XPCDecisionBridge.serviceUnavailableVerdict) }
            }
        case .runningBridgeLosesItsService:
            let bridge = FakeDecisionBridge()
            return try await withProvider([bridge]) { provider in
                outcome(provider, socketFlow()) { bridge.fail(XPCBridgeError.transportFailure) }
            }
        case .providerStopsWhileHeld:
            return try await withProvider([FakeDecisionBridge()]) { provider in
                let returned = provider.handleNewFlow(socketFlow())
                provider.settle()
                await provider.stopAndWait()
                return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
            }
        case .serviceDeniesAtOnce:
            return try await withProvider([FakeDecisionBridge(answer: .immediately(.deny))]) { provider in
                outcome(provider, socketFlow())
            }
        }
    }

    /// Pins invariants.md F01, F02, F03, F05, F07, F09, F10, F12 and X37: the provider's verdict and later resume for each case.
    @Test(
        "every no-decision case has today's fail mode",
        arguments: [
            NoDecisionCase.noBridgeConnected, .providerNotStarted, .providerStopped, .notASocketFlow, .the257thFlow, .flowWithoutEnvelope,
            .bridgeCompletesUnavailable, .runningBridgeLosesItsService, .providerStopsWhileHeld, .serviceDeniesAtOnce
        ])
    func everyNoDecisionCaseHasTodaysFailMode(row: NoDecisionCase) async throws {
        let observed = try await outcome(of: row)
        #expect(observed == row.expected, "\(row.id) \(row.situation)")
    }

    /// Pins invariants.md F03: the 256 held flows are not resumed by the 257th, and a slot frees when one is answered.
    @Test("a freed slot is used by the next flow")
    func aFreedSlotIsUsedByTheNextFlow() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        var first: StubSocketFlow?
        for number in 0..<256 {
            let flow = socketFlow()
            if number == 0 { first = flow }
            #expect(kind(provider.handleNewFlow(flow)) == "pause")
        }
        provider.settle()
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow", "the 257th flow gets no decision")
        bridge.completion(for: try #require(first).identifier)?(.allow)
        provider.settle()
        #expect(provider.pendingCount == 255)
        #expect(kind(provider.handleNewFlow(socketFlow())) == "pause", "a freed slot is used again")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F10: stopping cancels every pending request and timer and resumes nothing.
    @Test("stop cancels every pending flow and resumes none")
    func stopCancelsEveryPendingFlowAndResumesNone() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flows = [socketFlow(), socketFlow()]
        for flow in flows { #expect(kind(provider.handleNewFlow(flow)) == "pause") }
        provider.settle()
        #expect(provider.pendingCount == 2)
        await provider.stopAndWait()
        #expect(provider.pendingCount == 0)
        #expect(provider.resumed.isEmpty, "the framework owns held flows after teardown")
        #expect(Set(bridge.cancelled) == Set(flows.map(\.identifier)))
        #expect(bridge.cancelled.count == 2)
        #expect(bridge.stopCount == 1)
        bridge.completion(for: flows[0].identifier)?(.deny)  // a late answer after the stop
        provider.settle()
        #expect(provider.resumed.isEmpty)
    }

    /// Pins invariants.md F11: a duplicate or late answer resumes the flow once and changes nothing.
    @Test("a late or duplicate answer resumes the flow once")
    func aLateOrDuplicateAnswerResumesTheFlowOnce() async throws {
        let bridge = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [bridge])
        try await provider.startAndWaitForBridge()
        let flow = socketFlow()
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        provider.settle()
        let answer = try #require(bridge.completion(for: flow.identifier))
        answer(.allow)
        answer(.deny)
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["allow"])
        #expect(bridge.reports.isEmpty, "the ignored deny is not reported either")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F12: a denied flow is dropped and reported once as closed with no traffic, whether the deny comes while
    /// the flow is held or before `handleNewFlow` returns (K33).
    @Test("a denied flow is dropped and reported once as closed with no traffic")
    func aDeniedFlowIsDroppedAndReportedOnceAsClosedWithNoTraffic() async throws {
        let held = FakeDecisionBridge()
        let provider = RecordingFilterProvider(bridges: [held])
        try await provider.startAndWaitForBridge()
        let flow = socketFlow()
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        provider.settle()
        held.completion(for: flow.identifier)?(.deny)
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["drop"])
        #expect(provider.resumed.first?.flowID == flow.identifier)
        #expect(held.reports == [FakeDecisionBridge.Report(flowID: flow.identifier, disposition: .deny, sent: 0, received: 0, closed: true)])
        await provider.stopAndWait()

        let atOnce = FakeDecisionBridge(answer: .immediately(.deny))
        let second = RecordingFilterProvider(bridges: [atOnce])
        try await second.startAndWaitForBridge()
        let denied = socketFlow()
        #expect(kind(second.handleNewFlow(denied)) == "drop")
        second.settle()
        #expect(second.resumed.isEmpty, "a flow that was never paused is not resumed")
        #expect(atOnce.reports == [FakeDecisionBridge.Report(flowID: denied.identifier, disposition: .deny, sent: 0, received: 0, closed: true)])
        await second.stopAndWait()
    }

    /// Pins invariants.md F09: while the service is unreachable flows pass at once, and the provider tries again after 2 seconds.
    @Test("an unreachable service is retried after two seconds and flows pass meanwhile")
    func anUnreachableServiceIsRetriedAfterTwoSecondsAndFlowsPassMeanwhile() async throws {
        let unreachable = FakeDecisionBridge(startError: XPCBridgeError.notReady)
        let reachable = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [unreachable, reachable], clock: clock)
        try await provider.startAndWaitForBridge()
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow")
        #expect(provider.makeCount == 2)
        await clock.waitForSleepers(1)
        clock.advance(by: 1)
        #expect(clock.sleeperCount == 1, "the retry is still waiting after one second")
        #expect(provider.makeCount == 2, "no new attempt before the 2 second delay")
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow")
        clock.advance(by: 1)
        await provider.waitUntil("second attempt") { provider.makeCount >= 3 }
        provider.settle()
        #expect(reachable.startCount == 1)
        #expect(kind(provider.handleNewFlow(socketFlow())) == "pause", "once connected, flows are held for a decision")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F09, K21 and X39: a bridge that failed before its handler was set is dropped and replaced after 2 seconds.
    @Test("a bridge that failed before its handler was set is replaced")
    func aBridgeThatFailedBeforeItsHandlerWasSetIsReplaced() async throws {
        let failed = FakeDecisionBridge(failAtOnce: XPCBridgeError.transportFailure)
        let replacement = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [failed, replacement], clock: clock)
        try await provider.startAndWaitForBridge()
        provider.settle()
        #expect(kind(provider.handleNewFlow(socketFlow())) == "allow", "the dead bridge is dropped, so flows pass instead of being held")
        await clock.waitForSleepers(1)
        clock.advance(by: 2)
        await provider.waitUntil("reconnect") { replacement.startCount == 1 }
        provider.settle()
        #expect(kind(provider.handleNewFlow(socketFlow())) == "pause")
        await provider.stopAndWait()
    }

    /// Pins invariants.md F08 and X36: the provider's own backstop allows a held UDP flow after 8 seconds and cancels the request.
    @Test("the provider allows a held UDP flow after eight seconds")
    func theProviderAllowsAHeldUDPFlowAfterEightSeconds() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        try await provider.startAndWaitForBridge()
        let flow = socketFlow(protocolNumber: IPPROTO_UDP)
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 7.5)
        provider.settle()
        #expect(clock.sleeperCount == 1, "the backstop is still waiting at 7.5 seconds")
        #expect(provider.resumed.isEmpty, "still held at 7.5 seconds")
        clock.advance(by: 0.5)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["allow"])
        #expect(bridge.cancelled == [flow.identifier])
        await provider.stopAndWait()
    }

    /// Pins invariants.md K33 (BUG-PLAT-05): a flow decided at once is allowed by `handleNewFlow` itself and never resumed later.
    @Test("a flow decided at once is allowed by handleNewFlow and never resumed later")
    func aFlowDecidedAtOnceIsNotResumedAfterHandleNewFlowReturnsPause() async throws {
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(answer: .immediately(.allow))])
        try await provider.startAndWaitForBridge()
        let returned = kind(provider.handleNewFlow(socketFlow()))
        provider.settle()
        #expect(returned == "allow")
        #expect(provider.resumed.count == 0)
        #expect(provider.pendingCount == 0, "nothing is left held")
        await provider.stopAndWait()
    }

    /// Pins invariants.md K33 (BUG-PLAT-05) and F09: a service lost while `handleNewFlow` is still deciding lets the flow through
    /// from `handleNewFlow`; the provider's fail-open sweep does not resume a flow that was never paused.
    @Test("a service lost before handleNewFlow returns allows the flow without a resume")
    func aServiceLostBeforeHandleNewFlowReturnsAllowsTheFlowWithoutAResume() async throws {
        let provider = RecordingFilterProvider(bridges: [FakeDecisionBridge(answer: .loseService(XPCBridgeError.transportFailure))])
        try await provider.startAndWaitForBridge()
        let returned = kind(provider.handleNewFlow(socketFlow()))
        provider.settle()
        #expect(returned == "allow")
        #expect(provider.resumed.count == 0)
        #expect(provider.pendingCount == 0)
        await provider.stopAndWait()
    }
}
