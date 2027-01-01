import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// Allow, Ask and Block for a whole app: what the rules behind them do to connections, and what the Apps page says about them.
@MainActor @Suite(.publicSuffixList)
struct AppAccessTests {
    private let tool = AppSubject(path: "/opt/tool")
    private let signed = AppSubject(path: "/Applications/Mail.app/Contents/MacOS/Mail", codeIdentifier: "com.example.mail", teamIdentifier: "TEAM123456")

    private let signature = CodeSignatureInfo(identifier: "com.example.mail", teamIdentifier: "TEAM123456")
    /// The filter checked the signature every time.
    private var checked: SeenProgram { .seen(signed.path, as: signature) }

    private func repository(_ mode: OperationMode = .interactive) -> RuleRepository {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.controls.operationMode = mode
        return graph.store.repository
    }
    private func standing(_ subject: AppSubject, in repository: RuleRepository, apple: Bool = false) -> AppStanding? {
        AppStanding.evaluate(
            [subject], configuration: repository.configuration, profileID: repository.activeProfileID, allowApplePrograms: apple, at: repository.now)[
                subject.path]
    }
    /// What the policy engine decides for one connection of the program.
    private func verdict(_ subject: AppSubject, to host: String, in repository: RuleRepository) throws -> Action {
        var engine = try PolicyEngine(policy: repository.configuration.policy(forProfile: repository.activeProfileID))
        return engine.evaluate(
            Flow(
                id: "flow", process: subject.process, userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.9", remotePort: 443,
                verifiedHostnames: [host], timestamp: repository.now)
        ).action
    }

    @Test(
        "an app nobody decided about follows the choice for new apps",
        arguments: [(OperationMode.interactive, AppAccess.ask), (.silentAllow, .allow), (.silentDeny, .block)])
    func undecidedAppFollowsTheChoiceForNewApps(mode: OperationMode, access: AppAccess) throws {
        let found = try #require(standing(tool, in: repository(mode)))
        #expect(found.access == access)
        #expect(found.isDefault)
    }

    @Test("an app from Apple is allowed by the setting for them, and only by that")
    func appFromAppleIsAllowedByTheSettingForThem() {
        let apple = AppSubject(path: "/usr/libexec/thing", isApple: true)
        let repository = repository()
        #expect(standing(apple, in: repository, apple: true)?.access == .allow)
        #expect(standing(apple, in: repository, apple: false)?.access == .ask)
        #expect(standing(tool, in: repository, apple: true)?.access == .ask)
    }

    @Test("a tool from Apple that runs other people's scripts still asks")
    func scriptingToolFromAppleStillAsks() {
        let perl = AppSubject(path: "/usr/bin/perl", codeIdentifier: "com.apple.perl", isApple: true)
        #expect(standing(perl, in: repository(), apple: true)?.access == .ask)
    }

    @Test("a decision is shown and holds for the app's connections", arguments: AppAccess.allCases)
    func decisionIsShownAndHolds(access: AppAccess) throws {
        let repository = repository()
        try repository.setAccess(access, for: tool, pathOnly: false)
        let found = try #require(standing(tool, in: repository))
        #expect(found.access == access)
        #expect(!found.isDefault)
        #expect(try verdict(tool, to: "api.example.com", in: repository) == access.action)
        #expect(standing(signed, in: repository)?.isDefault == true, "another app is not touched")
    }

    @Test("a new decision replaces the old one and nil forgets it")
    func newDecisionReplacesTheOldOne() throws {
        let repository = repository()
        try repository.setAccess(.block, for: tool, pathOnly: false)
        try repository.setAccess(.allow, for: tool, pathOnly: false)
        #expect(repository.rules.count == 1)
        #expect(standing(tool, in: repository)?.access == .allow)
        try repository.setAccess(nil, for: tool, pathOnly: false)
        #expect(repository.rules.isEmpty)
        #expect(standing(tool, in: repository)?.isDefault == true)
    }

    @Test("rules for single places are counted, kept, and lose only against Block")
    func rulesForSinglePlacesAreKept() throws {
        let repository = repository()
        var place = Rule(id: "place", action: .allow)
        place.process = IdentityPattern(path: tool.path)
        place.destination = Destination(.host, "good.example.com")
        try repository.add(place, approved: true)
        try repository.setAccess(.ask, for: tool, pathOnly: false)
        #expect(standing(tool, in: repository)?.exceptions == 1)
        #expect(try verdict(tool, to: "good.example.com", in: repository) == .allow)
        try repository.setAccess(.block, for: tool, pathOnly: false)
        #expect(try verdict(tool, to: "good.example.com", in: repository) == .deny, "blocked means blocked")
        #expect(repository.rules.contains { $0.id == "place" })
    }

    /// "Allow" on a blocked connection lifts one place to the priority of the block, so that it gets through. Blocked chosen after that closes it.
    @Test("Blocked chosen last closes a place allowed over an earlier block, and undoing opens it again", arguments: [false, true])
    func blockedChosenLastClosesAllowedPlaces(timed: Bool) throws {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let repository = graph.store.repository
        try repository.setAccess(.block, for: tool, pathOnly: false)
        var place = Rule(id: "place", action: .allow, priority: RulePriority.extraHigh)
        place.process = IdentityPattern(path: tool.path)
        place.destination = Destination(.host, "good.example.com")
        if timed { place.lifetime = Lifetime(.untilDate, deadline: repository.now.addingTimeInterval(300)) }
        try repository.add(place, approved: true)
        #expect(try verdict(tool, to: "good.example.com", in: repository) == .allow, "the place was allowed last")
        try graph.history.perform("Change App Access") { try repository.setAccess(.block, for: tool, pathOnly: false) }
        #expect(try verdict(tool, to: "good.example.com", in: repository) == .deny, "blocked was chosen last")
        #expect(repository.rules.contains { $0.id == "place" }, "the place stays in the list")
        graph.history.undo()
        #expect(try verdict(tool, to: "good.example.com", in: repository) == .allow, "one Undo takes all of it back")
    }

    /// The block is about every place of the app, also one reached through a helper. A rule for another direction, another user or one that is
    /// switched off was decided about something else.
    @Test("choosing Blocked closes places allowed through a helper and leaves other users' and switched-off ones as they are")
    func blockedLeavesNarrowerRulesAlone() throws {
        func allow(_ id: String, _ change: (inout Rule) -> Void) -> Rule {
            var rule = Rule(id: id, action: .allow, priority: RulePriority.extraHigh)
            rule.process = IdentityPattern(path: tool.path)
            rule.destination = Destination(.host, "\(id).example.com")
            change(&rule)
            return rule
        }
        let repository = repository()
        let others = [
            allow("incoming") { $0.direction = .incoming }, allow("off") { $0.enabled = false }, allow("theirs") { $0.userID = getuid() + 1 }
        ]
        try repository.add(others + [allow("helper") { $0.helper = IdentityPattern(path: "/opt/helper") }], approved: true)
        try repository.setAccess(.block, for: tool, pathOnly: false)
        #expect(repository.rule("helper")?.priority == RulePriority.regular, "blocked means blocked, also for what goes through a helper")
        for rule in others { #expect(repository.rule(rule.id)?.priority == RulePriority.extraHigh, "\(rule.id)") }
    }

    @Test("deciding about an app leaves what another user of this Mac decided about it", arguments: [AppAccess.allow, .block, nil])
    func anotherUsersDecisionStays(access: AppAccess?) throws {
        var whole = Rule(id: "theirs", action: .deny, priority: RulePriority.extraHigh)
        whole.process = IdentityPattern(path: tool.path)
        whole.userID = getuid() + 1
        var place = whole
        place.id = "their-place"
        place.destination = Destination(.host, "example.com")
        let repository = repository()
        try repository.add([whole, place], approved: true)
        #expect(standing(tool, in: repository)?.exceptions == 0, "the page counts no places of another user")
        try repository.setAccess(access, for: tool, pathOnly: false)
        #expect(repository.rule("theirs") != nil)
        #expect(repository.rule("their-place") != nil)
    }

    @Test("deciding about an app keeps a rule that is switched off", arguments: [AppAccess.allow, .block, nil])
    func aSwitchedOffRuleStays(access: AppAccess?) throws {
        var rule = Rule(id: "off", action: .deny, priority: RulePriority.extraHigh)
        rule.process = IdentityPattern(path: tool.path)
        rule.enabled = false
        let repository = repository()
        try repository.add([rule], approved: true)
        try repository.setAccess(access, for: tool, pathOnly: false)
        #expect(repository.rule("off")?.enabled == false)
    }

    /// macOS runs a downloaded app that was not moved from another random folder at every start, and the engine's block follows it.
    @Test("an app that macOS runs from another folder is shown as blocked, and can be allowed again")
    func aMovedDownloadKeepsItsDecision() throws {
        func app(_ folder: String) -> AppSubject {
            AppSubject(path: "/private/var/folders/ab/cd/T/AppTranslocation/\(folder)/d/Tool.app/Contents/MacOS/Tool")
        }
        let (first, next) = (app("11111111-1111-1111-1111-111111111111"), app("22222222-2222-2222-2222-222222222222"))
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        let repository = graph.store.repository
        try repository.setAccess(.block, for: first, pathOnly: true)
        #expect(standing(next, in: repository)?.access == .block)
        #expect(standing(next, in: repository)?.isDefault == false, "the page shows the block as the app's own")
        try graph.history.perform("Change App Access") { try repository.setAccess(.allow, for: next, pathOnly: true) }
        #expect(try verdict(next, to: "api.example.com", in: repository) == .allow, "the old block is replaced")
        graph.history.undo()
        #expect(try verdict(next, to: "api.example.com", in: repository) == .deny, "one Undo brings the block back")
        #expect(repository.rules.count == 1)
    }

    @Test("an allowed app still cannot reach a blocked site")
    func allowedAppStillCannotReachABlockedSite() throws {
        let repository = repository()
        try repository.setAccess(.allow, for: tool, pathOnly: false)
        try repository.blockSite("ads.example.com")
        #expect(try verdict(tool, to: "ads.example.com", in: repository) == .deny)
        #expect(try verdict(tool, to: "banner.ads.example.com", in: repository) == .deny, "everything under the site is blocked too")
        #expect(try verdict(tool, to: "api.example.com", in: repository) == .allow, "its neighbours are not")
    }

    @Test("a signed app is named by its developer's signature, or by its path when the setting says so")
    func signedAppIsNamedByItsSignature() throws {
        let repository = repository()
        let signed = signed.recognised(as: checked)
        try repository.setAccess(.allow, for: signed, pathOnly: false)
        let rule = try #require(repository.rules.first)
        #expect(rule.process == IdentityPattern(codeIdentifier: "com.example.mail", teamIdentifier: "TEAM123456", requireTrustedSignature: true))
        let moved = AppSubject(path: "/Applications/Old/Mail.app/Contents/MacOS/Mail", codeIdentifier: "com.example.mail", teamIdentifier: "TEAM123456")
        #expect(standing(moved, in: repository)?.access == .allow, "the decision survives a move")
        let impostor = AppSubject(path: signed.path, codeIdentifier: "com.example.mail", teamIdentifier: "OTHER56789")
        #expect(standing(impostor, in: repository)?.access == .ask, "another developer's program is not the app")
        try repository.setAccess(.allow, for: signed, pathOnly: true)
        #expect(repository.rules.map(\.process) == [IdentityPattern(path: signed.path)])
    }
}

extension AppAccessTests {
    /// What the filter says of the program; the file shows the signature in every case.
    private enum Report: CaseIterable { case notYet, checked, unchecked, both }
    private func seen(_ report: Report) -> SeenProgram? {
        switch report {
        case .notYet: nil
        case .checked: checked
        case .unchecked: .seen(signed.path, as: nil)
        case .both: .seen(signed.path, as: signature, varies: true)
        }
    }
    private func answer(_ signature: CodeSignatureInfo?, _ path: String? = nil, in repository: RuleRepository) throws -> Action {
        let process = AppSubject(path: path ?? signed.path).recognised(as: .seen(path ?? signed.path, as: signature))
        return try verdict(process, to: "api.example.com", in: repository)
    }

    // The app reads the signature from the file. The filter passes it on only when it could check the running program.
    @Test("a decision on the Apps page holds however the filter reports the app", arguments: Report.allCases, [AppAccess.allow, .block])
    private func decisionHoldsHoweverTheFilterReports(report: Report, access: AppAccess) throws {
        let repository = repository()
        let subject = signed.recognised(as: seen(report))
        try repository.setAccess(access, for: subject, pathOnly: false)
        // Allowed by a signature that the filter does not confirm after all, the app is asked about: another program may stand there.
        let isBySignature = access == .allow && (report == .notYet || report == .checked)
        #expect(try answer(nil, in: repository) == (isBySignature ? .ask : access.action))
        #expect(try answer(signature, in: repository) == access.action)
        #expect(standing(subject, in: repository)?.access == access)
        #expect(repository.rules.first?.process?.path == (isBySignature ? nil : signed.path))
        let other: AppAccess = access == .allow ? .block : .allow
        try repository.setAccess(other, for: subject, pathOnly: false)
        #expect(standing(subject, in: repository)?.access == other)
        #expect(repository.rules.firsts.count == 1, "the other choice takes its place")
        #expect(try answer(signature, in: repository) == other.action)
    }

    @Test("a blocked app stays blocked when it is updated in place, moved, or started from another folder", arguments: Report.allCases)
    private func aBlockGoesWithTheApp(report: Report) throws {
        let repository = repository(.silentAllow)
        try repository.setAccess(.block, for: signed.recognised(as: seen(report)), pathOnly: false) { _ in true }
        #expect(try answer(nil, in: repository) == .deny, "the running program is no longer the file's")
        #expect(try answer(signature, "/Volumes/Mail/Mail.app/Contents/MacOS/Mail", in: repository) == .deny)
        #expect(repository.rules.count == 2 && repository.rules.firsts.map(\.process) == [IdentityPattern(path: signed.path)])
        // By location only, as the setting says.
        try repository.setAccess(.block, for: signed.recognised(as: seen(report)), pathOnly: true) { _ in true }
        #expect(repository.rules.map(\.process) == [IdentityPattern(path: signed.path)])
    }

    @Test("an app that the filter could not check is allowed for good, also once it can be checked again")
    func anAllowLiftsABlockBySignature() throws {
        let repository = repository()
        try repository.setAccess(.block, for: signed.recognised(as: checked), pathOnly: false)
        try repository.delete(ruleIDs: repository.rules.map(\.id))
        var answered = Rule(id: "answered", action: .deny, priority: RulePriority.regular)
        answered.process = signed.signed
        try repository.add(answered, approved: true)
        try repository.setAccess(.allow, for: signed.recognised(as: seen(.unchecked)), pathOnly: false) { _ in true }
        #expect(repository.rule("answered") == nil)
        #expect(try answer(signature, in: repository) == .allow)
        #expect(try answer(nil, in: repository) == .allow)
    }

    @Test("blocking again by location keeps an older block by signature, which holds the app in other folders")
    func blockBySignatureIsNotGivenUp() throws {
        let repository = repository()
        let moved = "/Applications/Old/Mail.app/Contents/MacOS/Mail"
        try repository.setAccess(.block, for: signed.recognised(as: checked), pathOnly: false)
        #expect(try answer(signature, moved, in: repository) == .deny)
        try repository.setAccess(.block, for: signed.recognised(as: seen(.both)), pathOnly: false)
        #expect(try answer(signature, moved, in: repository) == .deny)
        #expect(try answer(nil, in: repository) == .deny)
        try repository.setAccess(.allow, for: signed.recognised(as: seen(.both)), pathOnly: false)
        #expect(repository.rules.count == 1, "one choice takes both away")
    }

    @Test("an app that only a rule by signature blocks is shown as blocked where the filter checks it every time, and blocking it again helps")
    func blockedIsSaidOfTheCheckedProgram() throws {
        let repository = repository(.silentAllow)
        var answered = Rule(id: "answered", action: .deny, priority: RulePriority.regular)
        answered.process = signed.signed
        try repository.add(answered, approved: true)
        let record = DestinationRecord(
            key: "r", processPath: signed.path, destination: "a.example", addresses: ["192.0.2.9"], firstSeen: .distantPast, lastSeen: .distantPast)
        func status(_ subject: AppSubject) -> DestinationStatus.Kind? {
            DestinationStatus.evaluate(
                [record], configuration: repository.configuration, profileID: nil, groupNames: [:], subjects: [signed.path: subject], at: repository.now)[
                    record.key]?.kind
        }
        #expect(standing(signed.recognised(as: checked), in: repository)?.access == .block)
        #expect(status(signed.recognised(as: checked)) == .blocked)
        for report in [Report.both, .unchecked] {
            #expect(standing(signed.recognised(as: seen(report)), in: repository)?.access == .allow, "it connected while the filter could not check it")
            #expect(status(signed.recognised(as: seen(report))) == .unknown)
        }
        let updated = signed.recognised(as: seen(.both))
        try repository.setAccess(.block, for: updated, pathOnly: false)
        #expect(standing(updated, in: repository)?.access == .block && status(updated) == .blocked)
        #expect(repository.rules.firsts.count == 1 && repository.rules.count == 2)
    }

    @Test("allowing a changed copy that never connected leaves the real app blocked")
    func aChangedCopyTakesNoBlockAway() throws {
        let repository = repository()
        try repository.setAccess(.block, for: signed.recognised(as: checked), pathOnly: false)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("changed".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try repository.setAccess(.allow, for: AppSubject(path: file.path, signature: signature), pathOnly: false)
        #expect(try answer(signature, in: repository) == .deny)
        #expect(try answer(nil, file.path, in: repository) == .allow)
    }

    @Test("allowing a program that the filter did not recognise as the real app leaves the real app blocked")
    func claimedSignatureDeletesNoBlock() throws {
        let repository = repository()
        try repository.setAccess(.block, for: signed.recognised(as: checked), pathOnly: false)
        let path = "/Users/someone/Downloads/Mail"
        let copy = AppSubject(path: path, signature: signature).recognised(as: .seen(path, as: nil))
        try repository.setAccess(.allow, for: copy, pathOnly: false)
        #expect(try answer(signature, in: repository) == .deny)
        #expect(try answer(nil, path, in: repository) == .allow)
    }

    @Test("a certificate that Apple did not issue names nobody's team")
    func selfMadeCertificateIsNamedByPath() {
        var signature = CodeSignatureInfo(identifier: "com.example.mail", teamIdentifier: "TEAM123456")
        signature.adHoc = true
        let subject = AppSubject(path: "/Users/someone/Downloads/Mail", signature: signature)
        #expect(subject.pattern(pathOnly: false) == IdentityPattern(path: subject.path) && subject.signed == nil)
        let real = IdentityPattern(codeIdentifier: "com.example.mail", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
        #expect(!subject.isNamed(by: real), "a rule about the real app is not about this one")
        #expect(signed.isNamed(by: real))
    }

    @Test("only a decision to block the whole app stops its places for good, not the choice for new apps")
    func wholeAppBlockStopsItsPlaces() {
        let decided = AppStanding(access: .block, ruleID: "r", exceptions: 0)
        #expect(decided.stopsWholeApp(.blocked) && decided.stopsWholeApp(nil))
        #expect(!decided.stopsWholeApp(.allowed))
        #expect(!AppStanding(access: .block, ruleID: nil, exceptions: 0).stopsWholeApp(.blocked))
        #expect(!AppStanding(access: .allow, ruleID: "r", exceptions: 0).stopsWholeApp(.blocked))
    }
}
