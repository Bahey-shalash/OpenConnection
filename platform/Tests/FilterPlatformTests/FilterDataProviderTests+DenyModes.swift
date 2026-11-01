import Clocks
import Darwin
import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The provider in the deny modes of the fail-mode setting (DIP-PLAT-03, owner decision 1): the rows of the wave 2 table
/// (`FilterDataProviderTests+NoDecision`) whose verdict the provider decides itself, with what each deny mode makes of them.
extension FilterDataProviderTests {
    /// One row: the situation, and what the provider does with a flow in it in `denyOnOverload` and in `denyAll`.
    enum DenyModeCase: Sendable, CustomTestStringConvertible {
        case noBridgeConnected, providerNotStarted, providerStopped, notASocketFlow, the257thFlow, serviceLostWhileHeld
        case providerStopsWhileHeld, serviceLostBeforeReturn

        var id: String {
            switch self {
            case .noBridgeConnected, .providerNotStarted, .providerStopped: "F01"
            case .notASocketFlow: "F02"
            case .the257thFlow: "F03"
            case .serviceLostWhileHeld: "F09"
            case .providerStopsWhileHeld: "F10"
            case .serviceLostBeforeReturn: "K33"
            }
        }
        var situation: String {
            switch self {
            case .noBridgeConnected: "no bridge connected"
            case .providerNotStarted: "provider not started"
            case .providerStopped: "provider stopped"
            case .notASocketFlow: "flow is not a socket flow"
            case .the257thFlow: "256 flows are already held (the 257th)"
            case .serviceLostWhileHeld: "the running bridge loses its service while a flow is held"
            case .providerStopsWhileHeld: "the provider stops while a flow is held"
            case .serviceLostBeforeReturn: "the service is lost before handleNewFlow returns"
            }
        }
        func expected(in mode: FilterFailMode) -> Outcome {
            let denyAll = mode == .denyAll
            switch self {
            case .noBridgeConnected, .serviceLostBeforeReturn: return Outcome(returned: denyAll ? "drop" : "allow", resumed: nil)
            case .providerNotStarted, .providerStopped, .notASocketFlow: return Outcome(returned: "allow", resumed: nil)
            case .the257thFlow: return Outcome(returned: "drop", resumed: nil)
            case .serviceLostWhileHeld: return Outcome(returned: "pause", resumed: denyAll ? "drop" : "allow")
            case .providerStopsWhileHeld: return Outcome(returned: "pause", resumed: nil)
            }
        }
        var testDescription: String { "\(id) \(situation)" }
    }

    func outcome(of row: DenyModeCase, in mode: FilterFailMode) async throws -> Outcome {
        switch row {
        case .noBridgeConnected:
            return try await withProvider([FakeDecisionBridge(startError: XPCBridgeError.notReady)], mode: mode) { outcome($0, socketFlow()) }
        case .providerNotStarted:
            return try await withProvider([FakeDecisionBridge()], mode: mode, started: false) { outcome($0, socketFlow()) }
        case .providerStopped:
            return try await withProvider([FakeDecisionBridge()], mode: mode) { provider in
                await provider.stopAndWait()
                return outcome(provider, socketFlow())
            }
        case .notASocketFlow:
            return try await withProvider([FakeDecisionBridge()], mode: mode) { outcome($0, NEFilterFlow()) }
        case .the257thFlow:
            return try await withProvider([FakeDecisionBridge()], mode: mode) { provider in
                for _ in 0..<256 { #expect(kind(provider.handleNewFlow(socketFlow())) == "pause") }
                let result = outcome(provider, socketFlow())
                #expect(provider.failMode.counts.overloaded == 1, "the 257th is counted as overload")
                return result
            }
        case .serviceLostWhileHeld:
            let bridge = FakeDecisionBridge()
            return try await withProvider([bridge], mode: mode) { outcome($0, socketFlow()) { bridge.fail(XPCBridgeError.transportFailure) } }
        case .providerStopsWhileHeld:
            return try await withProvider([FakeDecisionBridge()], mode: mode) { provider in
                let returned = provider.handleNewFlow(socketFlow())
                provider.settle()
                await provider.stopAndWait()
                return Outcome(returned: kind(returned), resumed: provider.resumed.first.map { kind($0.verdict) })
            }
        case .serviceLostBeforeReturn:
            let bridge = FakeDecisionBridge(answer: .loseService(XPCBridgeError.transportFailure))
            return try await withProvider([bridge], mode: mode) { outcome($0, socketFlow()) }
        }
    }

    /// Pins invariants.md F01, F02, F03, F09, F10 and K33 in the deny modes: each row in `denyOnOverload` and in `denyAll`.
    @Test(
        "a no-decision case follows the deny mode",
        arguments: [
            DenyModeCase.noBridgeConnected, .providerNotStarted, .providerStopped, .notASocketFlow, .the257thFlow, .serviceLostWhileHeld,
            .providerStopsWhileHeld, .serviceLostBeforeReturn
        ], [FilterFailMode.denyOnOverload, .denyAll])
    func noDecisionCaseFollowsTheDenyMode(row: DenyModeCase, mode: FilterFailMode) async throws {
        let observed = try await outcome(of: row, in: mode)
        #expect(observed == row.expected(in: mode), "\(row.id) \(row.situation) in \(mode.rawValue)")
    }

    /// Pins invariants.md F08 in denyAll: the provider's own backstop drops a held UDP flow after 8 seconds and cancels the request.
    @Test("the provider backstop drops a held flow in denyAll")
    func theProviderBackstopDropsAHeldFlowInDenyAll() async throws {
        let bridge = FakeDecisionBridge()
        let clock = ManualClock()
        let provider = RecordingFilterProvider(bridges: [bridge], clock: clock)
        provider.failMode.learn(.denyAll)
        try await provider.startAndWaitForBridge()
        let flow = socketFlow(protocolNumber: IPPROTO_UDP)
        #expect(kind(provider.handleNewFlow(flow)) == "pause")
        await clock.waitForSleepers(1)
        clock.advance(by: 8)
        await provider.waitUntil("backstop") { !provider.resumed.isEmpty }
        provider.settle()
        #expect(provider.resumed.map { kind($0.verdict) } == ["drop"])
        #expect(bridge.cancelled == [flow.identifier])
        #expect(provider.failMode.counts == FilterAvailabilityReport(withoutDecision: 1, overloaded: 0, denied: 1))
        await provider.stopAndWait()
    }
}
