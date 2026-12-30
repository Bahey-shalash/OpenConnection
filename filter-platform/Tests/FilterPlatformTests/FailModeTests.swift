import Foundation
import PolicyWire
import Testing

@testable import FilterPlatform

/// The filter's one policy for flows without a decision (DIP-PLAT-03, owner decision 1): every situation in every mode, and the deny
/// modes' counterparts of the wave 2 fail-mode tables (`FilterDataProviderTests+NoDecision`, `XPCDecisionBridgeIntegrationTests+FailOpen`),
/// which stay the default mode's tests. The provider and the bridge in the deny modes are tested with those two types.
struct FailModeTests {
    /// One situation and its verdict in each mode, written out rather than derived.
    struct Row: Sendable, CustomTestStringConvertible {
        let situation: NoDecision
        let allow: BridgeVerdict
        let denyOnOverload: BridgeVerdict
        let denyAll: BridgeVerdict
        init(_ situation: NoDecision, _ allow: BridgeVerdict, _ denyOnOverload: BridgeVerdict, _ denyAll: BridgeVerdict) {
            self.situation = situation
            self.allow = allow
            self.denyOnOverload = denyOnOverload
            self.denyAll = denyAll
        }
        var testDescription: String { situation.rawValue }
    }

    /// invariants.md X37 and F01 to F13 (the mode half): the verdict of every situation in `allow`, `denyOnOverload` and `denyAll`.
    static let rows: [Row] = [
        Row(.notASocketFlow, .allow, .allow, .allow), Row(.providerStopped, .allow, .allow, .allow), Row(.noBridge, .allow, .allow, .deny),
        Row(.bridgeFailed, .allow, .allow, .deny), Row(.transportError, .allow, .allow, .deny), Row(.duplicateFlow, .allow, .allow, .deny),
        Row(.pendingFull, .allow, .deny, .deny), Row(.trackedFull, .allow, .deny, .deny), Row(.noEnvelope, .allow, .allow, .deny),
        Row(.encodeFailed, .allow, .allow, .deny), Row(.admissionRejected, .allow, .allow, .deny), Row(.malformedReply, .allow, .allow, .deny),
        Row(.silentService, .allow, .allow, .deny)
    ]

    @Test("every situation has a row in the verdict table")
    func everySituationHasARow() {
        #expect(Set(Self.rows.map(\.situation)) == Set(NoDecision.allCases), "every situation has a row")
        #expect(Self.rows.count == NoDecision.allCases.count, "no situation has two rows")
    }

    /// Pins invariants.md X37 and F01 to F13 (the mode half): the verdict of every situation in every mode, and a mode this build
    /// does not know is `allow`.
    @Test("a situation has its written-out verdict in every mode, and an unknown mode allows", arguments: FailModeTests.rows)
    func situationHasItsVerdictInEveryMode(row: Row) {
        let situation = row.situation
        #expect(FailMode(.allow).verdict(for: situation) == row.allow, "\(situation) in allow")
        #expect(FailMode(.denyOnOverload).verdict(for: situation) == row.denyOnOverload, "\(situation) in denyOnOverload")
        #expect(FailMode(.denyAll).verdict(for: situation) == row.denyAll, "\(situation) in denyAll")
        #expect(FailMode(.unknown("fromANewerApp")).verdict(for: situation) == .allow, "\(situation) in an unknown mode")
        #expect(situation.isOverload == (situation == .pendingFull || situation == .trackedFull), "\(situation) overload")
    }

    @Test("the default mode allows")
    func defaultModeAllows() {
        #expect(FailMode.allowAlways == FailMode(.allow))
        #expect(XPCDecisionBridge.serviceUnavailableVerdict == .allow, "the default mode's verdict")
    }

    /// The shared state starts in `allow`, counts every flow without a decision, overload and denials on their own, and gives the
    /// counts back when a report is lost.
    @Test("the state counts flows without a decision and overload on its own")
    func theStateCountsFlowsWithoutADecisionAndOverloadOnItsOwn() {
        let state = FailModeState()
        #expect(state.current == .allowAlways, "allow until a mode is learned")
        #expect(state.verdict(for: .pendingFull) == .allow)
        #expect(state.verdict(for: .noBridge) == .allow)
        state.learn(.denyAll)
        #expect(state.current == FailMode(.denyAll))
        #expect(state.verdict(for: .trackedFull) == .deny)
        #expect(state.verdict(for: .notASocketFlow) == .allow)
        #expect(state.counts == FilterAvailabilityReport(withoutDecision: 4, overloaded: 2, denied: 1))
        let report = state.takeReport()
        #expect(report == FilterAvailabilityReport(withoutDecision: 4, overloaded: 2, denied: 1))
        #expect(state.counts == FilterAvailabilityReport())
        _ = state.verdict(for: .silentService)
        state.restore(report)
        #expect(state.counts == FilterAvailabilityReport(withoutDecision: 5, overloaded: 2, denied: 2))
        state.learn(.unknown("later"))
        #expect(state.verdict(for: .pendingFull) == .allow, "an unknown mode allows")
    }

    @Test("every reason is logged on its own, at the first, second, fourth, ... flow, and the bridge's own reason is left to it")
    func everyReasonIsLoggedOnItsOwn() {
        let state = FailModeState()
        let lines = (1...5).map { _ in state.count(.malformedReply).line }
        #expect(lines.map { $0 != nil } == [true, true, false, true, false])
        #expect(lines[3] == "flow allowed without a policy decision: malformedReply (4 so far)")
        state.learn(.denyAll)
        #expect(state.count(.admissionRejected).line == "flow denied without a policy decision: admissionRejected (1 so far)")
        #expect(state.count(.pendingFull).line == "flow denied without a policy decision: pendingFull (1 overloaded so far)")
        #expect(state.count(.trackedFull).line == "flow denied without a policy decision: trackedFull (2 overloaded so far)")
        #expect(state.count(.noEnvelope).line == nil)
    }

    /// F-02: a saved Block Everything or Silent Deny (`closed`) never allows a flow without a decision, in any setting, except the one case the
    /// framework owns (a provider that is stopped), so a saved block cannot turn into an allow by default.
    @Test("a closed protection never allows a flow without a decision, whatever the setting")
    func aClosedProtectionNeverAllows() {
        let settings: [FilterFailMode] = [.allow, .denyOnOverload, .denyAll, .unknown("laterMode")]
        for setting in settings {
            for situation in NoDecision.allCases {
                let verdict = FailMode(setting, protection: .closed).verdict(for: situation)
                if situation == .providerStopped {
                    #expect(verdict == .allow, "\(situation) in \(setting.rawValue) is the framework's")
                } else {
                    #expect(verdict == .deny, "\(situation) in \(setting.rawValue) must deny while closed")
                }
            }
        }
    }

    /// `ask` has no one to ask while the service is away, so it follows the chosen setting, as `open` does.
    @Test("ask follows the setting while the service is away")
    func askFollowsTheSetting() {
        for situation in NoDecision.allCases {
            #expect(FailMode(.allow, protection: .ask).verdict(for: situation) == FailMode(.allow).verdict(for: situation), "\(situation)")
            #expect(FailMode(.denyAll, protection: .ask).verdict(for: situation) == FailMode(.denyAll).verdict(for: situation), "\(situation)")
        }
    }

    @Test("the default never has a closed protection, and a closed one is never the default")
    func theDefaultIsOpen() {
        #expect(FailMode.allowAlways.protection == .open)
        #expect(FailModeState().current.protection == .open)
    }
}
