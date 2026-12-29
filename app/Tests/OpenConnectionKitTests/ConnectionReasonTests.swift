import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// "Why?" in words, from what the service answers.
@MainActor struct ConnectionReasonTests {
    private let entry = ExplainedRule(ruleID: "e", action: .deny, groupID: "ads", isBlocklist: true, destination: "ads.example.com")
    private func names(blocksEverything: Bool = false) -> ConnectionReason.Names {
        ConnectionReason.Names(
            list: { ["ads": "Ads", "more": "More"][$0] }, profile: { ["home": "Home"][$0] },
            rule: { $0 == "mine" ? Rule(id: "mine", action: .deny, destination: Destination(.host, "x.example")) : nil }, blocksEverything: blocksEverything)
    }
    private func reply(
        _ verdict: ExplainedVerdict, otherwise: ExplainedVerdict? = nil, lookup: ExplainedLookup? = nil, exceptions: [ExplainedException] = [],
        profile: String? = nil
    ) -> ExplainReply {
        ExplainReply(
            revision: 1, activeProfileID: profile, mode: .interactive, lookup: lookup, connection: verdict, connectionOtherwise: otherwise, matching: [],
            exceptions: exceptions, addressRulesChecked: true)
    }

    @Test("a name lookup that a list refuses is named before the connection, with the next thing that blocks it")
    func listAtTheLookupComesFirst() {
        let more = ExplainedRule(ruleID: "m", action: .deny, groupID: "more", isBlocklist: true, destination: "example.com")
        let reason = ConnectionReason(
            reply(
                ExplainedVerdict(action: .allow, reason: ""), lookup: ExplainedLookup(blockingEnabled: true, blockedBy: entry, otherwiseBlockedBy: more),
                profile: "home"), names: names())
        #expect(reason.access == .block)
        #expect(reason.title == "Blocked by the list “Ads”.")
        #expect(reason.details == ["Entry in the list: ads.example.com", "Without that: Blocked by the list “More”.", "Profile in use: Home"])
    }

    @Test("without the list at the lookup the connection's own verdict is what would happen")
    func connectionVerdictFollowsTheLookup() {
        let reason = ConnectionReason(
            reply(ExplainedVerdict(action: .ask, reason: ""), lookup: ExplainedLookup(blockingEnabled: true, blockedBy: entry)), names: names())
        #expect(reason.details.last == "Without that: Asks, because no rule decides about it.")
    }

    @Test("a rule of the user's is told as the rule it is")
    func ownRuleIsDescribed() {
        let mine = ExplainedRule(ruleID: "mine", action: .deny, destination: "x.example")
        let reason = ConnectionReason(
            reply(ExplainedVerdict(action: .deny, rule: mine, reason: ""), otherwise: ExplainedVerdict(action: .allow, reason: "")), names: names())
        #expect(reason.title.hasPrefix("Blocked by your rule: "))
        #expect(reason.title.contains("x.example"))
        #expect(reason.details == ["Without that: Allowed, because no rule blocks it."])
    }

    @Test("a site blocked for what it points to says which name that is")
    func theNameBehindASiteIsTold() {
        let lookup = ExplainedLookup(blockingEnabled: true, blockedBy: entry, aliases: ["x.ads.example.com"], blockedAlias: "x.ads.example.com")
        let reason = ConnectionReason(reply(ExplainedVerdict(action: .allow, reason: ""), lookup: lookup), names: names())
        #expect(reason.title == "Blocked by the list “Ads”.")
        #expect(reason.details.prefix(2) == ["This site points to x.ads.example.com.", "Entry in the list: ads.example.com"])
    }

    @Test("Block Everything is named only while it is on")
    func blockEverythingIsNamed() {
        let blocked = reply(ExplainedVerdict(action: .deny, reason: ""))
        #expect(ConnectionReason(blocked, names: names(blocksEverything: true)).title == "Blocked, because “Block Everything” is on.")
        #expect(ConnectionReason(blocked, names: names()).title == "Blocked, because no rule allows it.")
    }

    @Test("an exception that is in force is mentioned")
    func exceptionIsMentioned() {
        let exception = ExplainedException(groupID: "ads", exception: ListException(id: "1", name: "ads.example.com"))
        let reason = ConnectionReason(reply(ExplainedVerdict(action: .allow, reason: ""), exceptions: [exception]), names: names())
        #expect(reason.details == ["The list “Ads” leaves out ads.example.com because you allowed it."])
    }
}
