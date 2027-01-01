import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// "Why?" in words, from what the service answers.
@MainActor struct ConnectionReasonTests {
    private let entry = ExplainedRule(ruleID: "e", action: .deny, groupID: "ads", isBlocklist: true, destination: "ads.example.com")
    private func names() -> ConnectionReason.Names {
        ConnectionReason.Names(
            list: { ["ads": "Ads", "more": "More"][$0] }, profile: { ["home": "Home"][$0] },
            rule: { $0 == "mine" ? Rule(id: "mine", action: .deny, destination: Destination(.host, "x.example")) : nil })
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

    @Test("a second entry of the same list is not told as another reason")
    func sameListIsNotNamedTwice() {
        let parent = ExplainedRule(ruleID: "p", action: .deny, groupID: "ads", isBlocklist: true, destination: "example.com")
        let lookup = ExplainedLookup(blockingEnabled: true, blockedBy: entry, otherwiseBlockedBy: parent)
        let reason = ConnectionReason(reply(ExplainedVerdict(action: .allow, reason: ""), lookup: lookup), names: names())
        #expect(reason.details == ["Entry in the list: ads.example.com"])
    }

    @Test("what decided is named, so that the person can be taken to it")
    func theDeciderIsNamed() {
        func decider(_ verdict: ExplainedVerdict, lookup: ExplainedLookup? = nil, profile: String? = nil) -> ConnectionReason.Decider? {
            ConnectionReason(reply(verdict, lookup: lookup, profile: profile), names: names()).decidedBy
        }
        let mine = ExplainedRule(ruleID: "mine", action: .deny, destination: "x.example")
        let nothing = ExplainedVerdict(action: .ask, reason: "")
        #expect(decider(ExplainedVerdict(action: .deny, rule: mine, reason: "")) == .rule("mine"))
        #expect(
            decider(nothing, lookup: ExplainedLookup(blockingEnabled: true, blockedBy: entry))
                == .list(group: "ads", entry: "e", site: "ads.example.com"))
        #expect(decider(nothing) == .noRule(profile: nil))
        #expect(decider(nothing, profile: "home") == .noRule(profile: "home"))
        #expect(decider(ExplainedVerdict(action: .deny, reason: "", cause: .blockEverything)) == .blockEverything)
        #expect(decider(ExplainedVerdict(action: .allow, reason: "", cause: .appleProgram)) == .appleApps)
        #expect(decider(ExplainedVerdict(action: .allow, reason: "", cause: .ownTraffic)) == nil)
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

    @Test("what decides without a rule is named, and only then")
    func causeIsNamed() {
        func title(_ action: Action, _ cause: ExplainedCause?) -> String {
            ConnectionReason(reply(ExplainedVerdict(action: action, reason: "", cause: cause)), names: names()).title
        }
        #expect(title(.deny, .blockEverything) == "Blocked, because “Block Everything” is on.")
        #expect(title(.deny, nil) == "Blocked, because no rule allows it.")
        #expect(title(.allow, .appleProgram) == "Allowed, because it is part of macOS.")
        #expect(title(.allow, .nameLookup) == "Allowed, because macOS looks up names for your apps with it.")
        #expect(title(.allow, .ownTraffic) == "Allowed, because it is OpenConnection's own connection.")
        #expect(title(.allow, .protectionOff) == "Allowed, because protection is off.")
        #expect(title(.allow, nil) == "Allowed, because no rule blocks it.")
    }

    @Test("a connection that ended otherwise than the rules say now tells that first")
    func whatHappenedIsToldWhenTheRulesSayOtherwiseNow() {
        func earlier(_ outcome: MonitorOutcome, now action: Action) -> String? {
            let c = MonitorConnection(
                id: "c", processPath: "/usr/bin/curl", remoteAddress: "192.0.2.1", outcome: outcome, firstSeen: Date.now.addingTimeInterval(-300))
            return ConnectionReason(reply(ExplainedVerdict(action: action, reason: "")), names: names()).earlier(c)
        }
        #expect(earlier(.denied, now: .allow)?.hasPrefix("This connection was blocked ") == true)
        #expect(earlier(.denied, now: .ask) != nil)
        #expect(earlier(.denied, now: .deny) == nil)
        #expect(earlier(.allowed, now: .deny)?.hasPrefix("This connection was allowed ") == true)
        #expect(earlier(.allowed, now: .allow) == nil)
    }

    @Test("an exception that is in force is mentioned")
    func exceptionIsMentioned() {
        let exception = ExplainedException(groupID: "ads", exception: ListException(id: "1", name: "ads.example.com"))
        let reason = ConnectionReason(reply(ExplainedVerdict(action: .allow, reason: ""), exceptions: [exception]), names: names())
        #expect(reason.details == ["The list “Ads” leaves out ads.example.com because you allowed it."])
    }

    @Test("Why says blocked only of a program that is blocked both ways the filter reports it", arguments: [true, false])
    @MainActor func blockedBothWays(isBareBlocked: Bool) async throws {
        let backend = FakeBackend()
        await backend.setExplain { request in
            let isBlocked = request.process?.codeIdentifier != nil || isBareBlocked
            return ExplainReply(
                revision: 1, activeProfileID: nil, mode: .silentAllow, lookup: nil,
                connection: ExplainedVerdict(action: isBlocked ? .deny : .allow, reason: ""), connectionOtherwise: nil, matching: [], exceptions: [],
                addressRulesChecked: true)
        }
        let store = makeStore()
        await store.attach(backend)
        let path = "/opt/app"
        let connection = MonitorConnection(id: "c", processPath: path, remoteAddress: "192.0.2.1", firstSeen: .distantPast)
        let signature = CodeSignatureInfo(identifier: "com.example.app", teamIdentifier: "TEAM123456")
        store.repository.seenPrograms[path] = .seen(path, as: signature)
        #expect(try await store.mirror.reason(for: connection).access == .block)
        store.repository.seenPrograms[path] = .seen(path, as: signature, varies: true)
        #expect(try await store.mirror.reason(for: connection).access == (isBareBlocked ? .block : .allow))
    }
}

extension FakeBackend {
    fileprivate func setExplain(_ reply: @escaping @Sendable (ExplainRequest) -> ExplainReply) { explained = reply }
    func explain(_ request: ExplainRequest) async throws -> ExplainReply {
        guard let explained else { throw StoreError.invalid("not here") }
        return explained(request)
    }
}
