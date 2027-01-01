import PolicyCore
import Foundation
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// The rule editor's draft: how it round-trips a rule, parses ports and validates input, and what lifetimes it offers.
struct RuleDraftTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a typed link or app is written as the file the program runs from")
    func typedPathNamesTheRunningProgram() throws {
        let scratch = ScratchFolder("draft-path")
        let folder = try scratch.directory()
        let program = folder.appendingPathComponent("Tool.app/Contents/MacOS/Tool")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: program)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Tool"], format: .xml, options: 0)
        try info.write(to: folder.appendingPathComponent("Tool.app/Contents/Info.plist"))
        let link = folder.appendingPathComponent("tool")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        let running = try #require(program.withUnsafeFileSystemRepresentation { realpath($0!, nil) })
        defer { free(running) }
        for typed in [link.path, folder.appendingPathComponent("Tool.app").path, "/nowhere/tool"] {
            var draft = RuleDraft(now: now)
            draft.action = .deny
            draft.process.mode = .path
            draft.process.path = typed
            #expect(try draft.makeRule().process?.path == (typed.hasPrefix("/nowhere") ? typed : String(cString: running)), "\(typed)")
        }
    }

    @Test(
        "everything dropped on the place is in the field, once each",
        arguments: [
            (["ads.example.com", "example.org"], DestinationKind.domain, "ads.example.com, example.org"),
            (["192.0.2.1", "2001:db8::1"], .ip, "192.0.2.1, 2001:db8::1"),
            (["ads.example.com", "ads.example.com", "192.0.2.1", "192.0.2.1"], .domain, "ads.example.com, 192.0.2.1")
        ])
    func everythingDroppedIsInTheField(sites: [String], kind: DestinationKind, text: String) {
        for items in [sites.map(Carried.site), [.sites(sites)]] {
            var draft = RuleDraft(now: now)
            draft.fill(from: items)
            #expect(draft.destinationKind == kind)
            #expect(draft.destinationText == text)
        }
    }

    @Test("a new rule that says nothing about the connections cannot be made")
    func emptyRuleIsNotChosen() {
        var draft = RuleDraft(now: now)
        #expect(!draft.isChosen, "it would let every app connect everywhere")
        draft.notes = "for later"
        draft.lifetimeKind = .untilDate
        #expect(!draft.isChosen)
        draft.action = .deny
        #expect(draft.isChosen, "to block everything is a choice")
    }

    @Test("a site or an app is enough for a new rule")
    func siteOrAppIsChosen() {
        var site = RuleDraft(now: now)
        site.fill(from: [.site("ads.example.com")])
        #expect(site.isChosen)
        var app = RuleDraft(now: now)
        app.fill(from: [.app("/Applications/Example.app/Contents/MacOS/Example")])
        #expect(app.isChosen)
    }

    @Test("an address dropped together with a name is marked, and the rule waits until it is taken out")
    func addressAmongNamesIsMarked() throws {
        var draft = RuleDraft(now: now)
        draft.fill(from: [.site("ads.example.com"), .site("192.0.2.1")])
        let problems = draft.validate(now: now).filter { $0.severity == .error }
        #expect(problems.map(\.field) == ["Remote"])
        #expect(problems.first?.message.contains("192.0.2.1") == true)
        draft.destinationText = "ads.example.com"
        #expect(try draft.makeRule().destination == Destination(.domain, "ads.example.com"))
    }

    @Test("every field round-trips through the draft")
    func everyFieldRoundTripsThroughTheDraft() throws {
        var rule = Rule(id: "r1", action: .deny, priority: 2, destination: Destination(.cidr, "10.0.0.0/8"))
        rule.enabled = false
        rule.groupID = nil
        rule.profileID = nil
        rule.process = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        rule.helper = IdentityPattern(path: "/bin/zsh")
        rule.userID = 502
        rule.direction = .incoming
        rule.transport = .udp
        rule.protocolNumber = 17
        rule.notes = "hello"
        rule.ports = [PortRange(53), PortRange(8000, 8100)]
        rule.lifetime = Lifetime(.untilProcessExit, token: "tok")
        rule.hideFromMonitor = true
        rule.notify = true
        rule.playSound = true
        rule.requiresLocalIdentityBaseline = true
        let back = try RuleDraft(rule: rule, now: now).makeRule()
        #expect(back.id == "r1")
        #expect(back.action == .deny)
        #expect(back.enabled == false)
        #expect(back.priority == 2)
        #expect(back.process == rule.process)
        #expect(back.helper == rule.helper)
        #expect(back.userID == 502)
        #expect(back.direction == .incoming)
        #expect(back.transport == .udp)
        #expect(back.protocolNumber == 17)
        #expect(back.notes == "hello")
        #expect(RuleDraft.formatPorts(back.ports) == "53, 8000-8100")
        #expect(back.destination?.kind == .cidr)
        #expect(back.destination?.value == "10.0.0.0/8")
        #expect(back.lifetime?.kind == .untilProcessExit)
        #expect(back.lifetime?.token == "tok")
        #expect(back.hideFromMonitor == true)
        #expect(back.notify == true)
        #expect(back.playSound == true)
        #expect(back.requiresLocalIdentityBaseline == true)
    }

    @Test("a rule for one user starts with the user who makes it")
    func aRuleForOneUserStartsWithTheCurrentUser() throws {
        var draft = RuleDraft(now: now, userID: 777)
        #expect(try draft.makeRule().userID == nil)
        draft.restrictToUser = true
        #expect(try draft.makeRule().userID == 777)
        #expect(RuleDraft(now: now).userID == getuid())
    }

    @Test("an imported rule for a protocol number can be opened and saved")
    func importedProtocolNumberCanBeSaved() throws {
        var rule = Rule(id: "gre", action: .deny)
        rule.transport = .other
        rule.protocolNumber = 47
        var draft = RuleDraft(rule: rule, now: now)
        #expect(!draft.hasErrors)
        #expect(try draft.makeRule().protocolNumber == 47)
        #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: [try draft.makeRule()])) }
        draft.customProtocolNumber = "0"
        #expect(draft.hasErrors, "the rule engine refuses 0")
    }

    @Test("a list of ports parses and an empty one is empty")
    func listOfPortsParsesAndAnEmptyOneIsEmpty() throws {
        #expect(try RuleDraft.parsePorts("80, 443 8000-8100").count == 3)
        #expect(try RuleDraft.parsePorts("").isEmpty)
        #expect(try RuleDraft.parsePorts("80 8000 - 8100, 90 -91") == [PortRange(80), PortRange(8000, 8100), PortRange(90, 91)])
    }

    @Test("a port out of range, a backwards range or a word is refused", arguments: ["70000", "90-80", "http", "80 -", "- 80", "80 - 81 - 82"])
    func badPortsAreRefused(text: String) {
        #expect(throws: (any Error).self) { try RuleDraft.parsePorts(text) }
    }

    @Test("saving a rule without touching who it is about keeps the parts the editor does not show")
    func untouchedIdentityStaysWhole() throws {
        var rule = Rule(id: "r1", action: .allow)
        rule.process = IdentityPattern(path: "/opt/tools/sync", codeIdentifier: "sync")
        rule.helper = IdentityPattern(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl")
        var draft = RuleDraft(rule: rule, now: now)
        draft.notes = "changed"
        #expect(try draft.makeRule().process == rule.process, "without the path any program signed as sync would match")
        #expect(try draft.makeRule().helper == rule.helper)
        draft.process.codeIdentifier = "other"
        #expect(try draft.makeRule().process == IdentityPattern(codeIdentifier: "other"))
    }

    @Test("validation blocks bad input")
    func validationBlocksBadInput() throws {
        var d = RuleDraft(now: now)
        d.destinationKind = .domain
        d.destinationText = "not a domain!"
        #expect(d.hasErrors)
        d.destinationText = "example.com"
        #expect(!d.hasErrors)
        d.process.mode = .path
        d.process.path = "relative/path"
        #expect(d.hasErrors)
        d.process.path = "/bin/ls"
        #expect(!d.hasErrors)
        d.ports = "99999"
        #expect(d.hasErrors)
        d.ports = ""
        d.lifetimeKind = .untilLogout
        #expect(d.hasErrors)
        d.lifetimeToken = "session"
        #expect(!d.hasErrors)
        d.lifetimeToken = ""
        d.lifetimeKind = .untilLogin
        #expect(d.hasErrors, "an untilLogin rule needs a login-session token like the other token lifetimes")
        d.lifetimeToken = "session"
        #expect(!d.hasErrors)
        #expect(try d.makeRule().lifetime?.kind == .untilLogin)
        d.lifetimeKind = .forever
        d.transport = .other
        #expect(d.hasErrors)
        d.transport = nil
        d.customProtocolNumber = "300"
        #expect(d.hasErrors)
        d.customProtocolNumber = "47"
        #expect(!d.hasErrors)
        d.destinationKind = .ip
        d.destinationText = "999.1.1.1"
        #expect(d.hasErrors)
    }

    @Test("a list destination keeps one logical endpoint and does not warn")
    func listDestinationKeepsOneLogicalEndpointAndDoesNotWarn() throws {
        var d = RuleDraft(now: now)
        d.destinationKind = .host
        d.destinationText = "a.example.com, b.example.com"
        let rule = try d.makeRule()
        #expect(rule.destination?.values == ["a.example.com", "b.example.com"])
        #expect(rule.destination?.value == nil, "the engine requires value to be empty when a list is given")
        #expect(!d.hasErrors)
        #expect(d.validate(now: now).isEmpty, "the engine now evaluates every list entry, so there is no warning")
        _ = try PolicyEngine(policy: Policy(rules: [rule]))
        d.destinationKind = .ip
        d.destinationText = "192.0.2.1, 192.0.2.2"
        #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: [try d.makeRule()])) }
        d.destinationKind = .cidr
        d.destinationText = "10.0.0.0/8, 172.16.0.0/12"
        #expect(d.hasErrors, "a CIDR takes a single value")
        d.destinationText = "10.0.0.0/8"
        #expect(!d.hasErrors)
        #expect(try d.makeRule().destination?.value == "10.0.0.0/8")
    }

    @Test("making a rule throws with the first error")
    func makingARuleThrowsWithTheFirstError() {
        var d = RuleDraft(now: now)
        d.process.mode = .codeID
        #expect(throws: (any Error).self) { try d.makeRule() }
    }

    /// A date rule is live until its deadline is earlier than now (`Lifetime.hasExpired(at:)`), so the editor warns only after it.
    @Test("the expiry warning follows the engine's deadline rule")
    func expiryWarningFollowsTheEnginesDeadlineRule() {
        var draft = RuleDraft(now: now)
        draft.lifetimeKind = .untilDate
        draft.deadline = now
        #expect(!draft.validate(now: now).contains { $0.field == "Lifetime" })
        #expect(draft.validate(now: now.addingTimeInterval(1)).contains { $0.field == "Lifetime" && $0.severity == .warning })
    }

    /// Every lifetime PolicyCore says carries a token asks for one, and no other does.
    @Test(
        "the editor asks for a token exactly when PolicyCore says the lifetime needs one",
        arguments: [LifetimeKind.forever, .once, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin])
    func editorAsksForATokenExactlyWhenPolicyCoreSaysTheLifetimeNeedsOne(kind: LifetimeKind) {
        var draft = RuleDraft(now: now)
        draft.lifetimeKind = kind
        draft.deadline = now.addingTimeInterval(60)
        #expect(draft.validate(now: now).contains { $0.field == "Lifetime" && $0.severity == .error } == kind.requiresToken, "\(kind)")
    }

    @Test("the rule editor offers only lifetimes it can save, and an existing rule keeps its own")
    func ruleEditorOffersOnlyLifetimesItCanSave() throws {
        #expect(RuleDraft.offeredLifetimeKinds(current: .untilDate) == [.forever, .untilDate])
        for kind in RuleDraft.offeredLifetimeKinds(current: .forever) {
            var draft = RuleDraft(now: now)
            draft.lifetimeKind = kind
            #expect(!draft.hasErrors, "\(kind) asks for something the person cannot know")
        }
        for kind in [LifetimeKind.untilProcessExit, .untilLogin, .untilLogout, .untilRestart] {
            #expect(RuleDraft.offeredLifetimeKinds(current: kind) == [.forever, .untilDate, kind])
            var rule = Rule(id: "r", action: .deny)
            rule.lifetime = Lifetime(kind, token: "known")
            #expect(try RuleDraft(rule: rule, now: now).makeRule().lifetime == rule.lifetime)
        }
    }

    @Test("a new rule brought back follows the list it is opened from, and lets go of what was deleted")
    func resumedDraftFollowsTheList() {
        var kept = RuleDraft(now: now)
        kept.destinationKind = .domain
        kept.destinationText = "half.typed"
        kept.groupID = "gone"
        kept.profileID = "work"
        var start = RuleDraft(now: now)
        let elsewhere = kept.resumed(in: start, groups: [], profiles: ["work"])
        #expect(elsewhere.destinationText == "half.typed")
        #expect(elsewhere.groupID == nil)
        #expect(elsewhere.profileID == "work")
        start.groupID = "here"
        #expect(kept.resumed(in: start, groups: ["gone", "here"], profiles: []).groupID == "here")
        #expect(kept.resumed(in: start, groups: [], profiles: []).profileID == nil)
    }

    /// The mark is stored in English, because the list of these rules is found by it.
    @Test("the note of a rule from a question nobody answered reads in the app's language and keeps its mark", .shippedCatalogue("de"))
    func theMarkOfAnUnansweredQuestionIsTranslated() throws {
        var rule = Rule(id: "r", action: .deny, destination: Destination(.domain, "example.com"))
        rule.notes = "curl. " + RuleRepository.alertTimeoutMarker
        let shown = "curl. Automatisch angelegt, weil die Frage nicht rechtzeitig beantwortet wurde."
        #expect(rule.shownNotes == shown)
        var draft = RuleDraft(rule: rule, now: now)
        #expect(draft.notes == shown)
        #expect(try draft.makeRule().notes == rule.notes)
        draft.notes += " Mehr dazu."
        #expect(try draft.makeRule().notes == (rule.notes ?? "") + " Mehr dazu.")
    }

    @Test("an edit keeps what the editor does not show, so a rule that only notifies never starts to decide")
    func editKeepsWhatTheEditorDoesNotShow() throws {
        var rule = Rule(id: "r", action: .allow)
        rule.presentation = .notify
        rule.notificationCondition = .deniedOnly
        rule.bpfTarget = true
        rule.isApproved = false
        var draft = RuleDraft(rule: rule, now: now)
        draft.notes = "for the log"
        let saved = try draft.makeRule()
        #expect(saved.presentation == .notify)
        #expect(saved.notificationCondition == .deniedOnly)
        #expect(saved.bpfTarget == true)
        #expect(saved.isApproved == false)
        // Typed before the rule changed under the editor: what the editor does not show follows the rule as it is now.
        var changed = rule
        changed.notificationCondition = .allowedOnly
        let rebased = draft.rebased(from: RuleDraft(rule: rule, now: now), onto: RuleDraft(rule: changed, now: now))
        #expect(try rebased.makeRule().notificationCondition == .allowedOnly)
    }

    @Test("choosing a decision for a rule that only notifies makes it a rule that decides, and still notifies")
    func choosingADecisionMakesANotifyRuleDecide() throws {
        var rule = Rule(id: "r", action: .allow)
        rule.presentation = .notify
        var draft = RuleDraft(rule: rule, now: now)
        #expect(draft.decision == nil, "none is shown, so that choosing any is a change")
        #expect(RuleSummary.describe(rule) != RuleSummary.describe(Rule(id: "r", action: .allow)))
        draft.decision = .deny
        let saved = try draft.makeRule()
        #expect(saved.presentation == nil, "a rule that only notifies blocks nothing")
        #expect(saved.action == .deny)
        #expect(saved.notify == true)
    }
}
