import Foundation
import PolicyCore
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// How an alert is answered: the token chosen, the notes, the keyboard, an identity problem and the defaults the choice starts from.
extension AlertCoordinatorTests {
    /// A coordinator with a source, a store, a clock and a notifier that records what it posts. The other extension files use it too.
    func coordinatorWithNotifier(_ requests: [AlertRequest], clock: ManualClock = ManualClock(), store: RuleStore? = nil) async -> (
        AlertCoordinator, FakeSource, RuleStore, ManualClock, RecordingNotifier
    ) {
        let store = store ?? makeStore(clock)
        let source = FakeSource(requests)
        let c = AlertCoordinator()
        let n = RecordingNotifier()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.clock = clock
        c.context.settings = { store.settings.alert }
        c.context.activeProfileID = { store.activeProfileID }
        c.context.notifier = n
        await c.refresh()
        return (c, source, store, clock, n)
    }

    @Test("selecting a token builds the rule it names")
    func selectingATokenBuildsTheRuleItNames() async throws {
        let (c, _, store, _, _) = await coordinatorWithNotifier([sampleRequest(host: "www.example.org", port: 80)])
        let token = try #require(AlertRuleBuilder.tokens(for: c.queue.current!).first { $0.title == "Only www.example.org and port 80 TCP" })
        c.queue.select(token)
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        let r = try #require(store.rules.first)
        #expect(r.destination?.value == "www.example.org")
        #expect(RuleDraft.formatPorts(r.ports) == "80")
        #expect(r.transport == .tcp)
        #expect(c.queue.selectedTokenID == token.id)
    }

    @Test("the service remembers an app's signature with a rule, except for one that is known by its location only", arguments: [false, true])
    func signatureIsRememberedExceptForAnAppKnownByItsLocationOnly(pathOnly: Bool) async {
        let source = StoringSource(sampleRequest())
        let store = makeStore()
        store.settings.alert.preferPathBasedRules = pathOnly
        let c = AlertCoordinator()
        c.context.source = source
        c.context.settings = { store.settings.alert }
        await c.refresh()
        await c.submit(.allow)
        #expect(await source.remembered == [!pathOnly])
    }

    @Test("the notes are stored on the rule")
    func notesAreStoredOnTheRule() async throws {
        let (c, _, store, _, _) = await coordinatorWithNotifier([sampleRequest()])
        c.queue.choice.notes = "for the nightly job"
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(store.rules.first?.notes?.hasSuffix("for the nightly job") == true)
    }

    @Test("keyboard answers are ignored during the first second")
    func keyboardAnswersAreIgnoredDuringTheFirstSecond() async {
        let clock = ManualClock()
        let (c, source, _, _, _) = await coordinatorWithNotifier([sampleRequest()], clock: clock)
        await c.keyboardConfirm(.allow, by: .person)
        var n = await source.answers.count
        #expect(n == 0, "too early")
        clock.advance(by: 0.9)
        await c.keyboardConfirm(.allow, by: .person)
        n = await source.answers.count
        #expect(n == 0)
        clock.advance(by: 0.2)
        c.queue.choice.lifetime = .once
        await c.keyboardConfirm(.deny, by: .person)
        n = await source.answers.count
        #expect(n == 1)
    }

    @Test("a signature issue replaces the reply buttons and the timer denies it")
    func signatureIssueReplacesTheReplyButtonsAndTheTimerDeniesIt() async throws {
        let issue = SignatureIssue(kind: .suspicious, detail: "not trusted")
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: ["x.example.net"], processInstanceID: "i",
            signatureIssue: issue)
        let (c, source, store, _, _) = await coordinatorWithNotifier([r])
        #expect(c.identity.identityPanelVisible(c.queue.current!))
        #expect(issue.headline == "This app no longer carries the signature you made a rule for.")
        #expect(c.countdown.remainingSeconds != nil, "a timer runs even though automatic confirmation is off")
        c.disableIdentityCheck(by: .person)
        #expect(!c.identity.identityPanelVisible(c.queue.current!))
        c.queue.choice.lifetime = .forever
        await c.submit(.allow)
        #expect(store.rules.first?.process?.codeIdentifier == nil)
        #expect(store.rules.first?.process?.path == "/tmp/evil", "an unchecked program matches by path only")
        let n = await source.answers.count
        #expect(n == 1)
        // The timer denies an unresolved identity problem.
        let r2 = AlertRequest(
            flowID: "g", processPath: "/tmp/evil2", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i2", signatureIssue: issue)
        c.enqueue(r2)
        store.settings.alert.timeoutSeconds = 1
        for _ in 0..<40 where !c.queue.pending.isEmpty { await c.tick() }
        #expect(c.autoDecisions.last?.action == .deny)
    }

    @Test("a Block This App that fails leaves no choice of its own behind in the question")
    func aFailedBlockThisAppLeavesTheChoice() async {
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", remoteAddress: "203.0.113.9", remotePort: 443, processInstanceID: "i",
            signatureIssue: SignatureIssue(kind: .modified, detail: "changed"))
        let (c, source, _, _, _) = await coordinatorWithNotifier([r])
        let chosen = c.queue.choice
        await source.setFail(true)
        await c.denyAnyConnection()
        #expect(c.problem != nil && c.queue.pending.count == 1)
        // With the check switched off the same question offers Allow, with what is chosen.
        c.disableIdentityCheck(by: .person)
        #expect(c.queue.choice == chosen, "not every server, for good")
    }

    @Test("denying any connection makes an extra high priority rule")
    func denyingAnyConnectionMakesAnExtraHighPriorityRule() async throws {
        let r = AlertRequest(
            flowID: "f", processPath: "/tmp/evil", processCodeID: "com.example.evil", helperPath: "/usr/bin/curl", remoteAddress: "203.0.113.9",
            remotePort: 443,
            processInstanceID: "i", signatureIssue: SignatureIssue(kind: .modified, detail: "changed"))
        let (c, source, store, _, _) = await coordinatorWithNotifier([r])
        await c.denyAnyConnection()
        let rule = try #require(store.rules.first)
        #expect(rule.action == .deny)
        #expect(rule.priority == 2)
        #expect(rule.destination == nil)
        #expect(rule.helper == nil, "it blocks every connection of the app, not only those of the helper that asked")
        #expect(rule.lifetime == nil)
        let answers = await source.answers
        #expect(answers.map(\.1) == [.deny])
    }

    @Test("the defaults of the settings start the choice and the whole lifetime set is offered")
    func defaultsOfTheSettingsStartTheChoiceAndTheWholeLifetimeSetIsOffered() async {
        let store = makeStore()
        store.settings.alert.defaultScope = .domain
        store.settings.alert.defaultLifetime = .forever
        let (c, _, _, _, _) = await coordinatorWithNotifier([sampleRequest(host: "www.example.org")], store: store)
        #expect(c.queue.choice.scope == .domain)
        #expect(c.queue.choice.lifetime == .forever)
        #expect(
            Set(AlertRuleBuilder.lifetimes(for: c.queue.current!)) == Set(LifetimeOption.alertOptions),
            "the whole lifetime set is offered when tokens are known")
    }
}

/// Stores rules like the service does, and keeps what it was told about the signature.
private actor StoringSource: PromptSource {
    private var requests: [AlertRequest]
    private(set) var remembered: [Bool?] = []
    init(_ request: AlertRequest) { requests = [request] }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    func respond(to request: AlertRequest, action: Action) async throws { requests = [] }
    func storesRules(for request: AlertRequest) async -> Bool { true }
    func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome {
        requests = []
        remembered.append(rememberIdentity)
        return PromptOutcome(ruleStored: true, ruleID: rule?.id)
    }
}
