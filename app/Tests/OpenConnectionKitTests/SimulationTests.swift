import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// "Try Your Rules": a made-up connection is held against the rules, and that is all that happens (F-25 of the December 2026 audit: it counted as
/// a use of real rules and put a made-up question among the real ones).
@MainActor struct SimulationTests {
    private func askRule() -> Rule {
        var rule = Rule(id: "ask", action: .ask)
        rule.process = IdentityPattern(path: "/usr/bin/curl")
        return rule
    }

    @Test("trying asks no question, counts no use and shows no notification")
    func tryingChangesNothing() async throws {
        let notifier = RecordingNotifier()
        let model = AppGraph.testing(notifier: notifier)
        var deny = domainRule(.deny, "example.com", id: "deny")
        deny.notify = true
        deny.playSound = true
        try model.store.add(deny)
        try model.store.add(askRule())
        let sim = model.simulation
        sim.hostname = "example.com"
        sim.simulate()
        #expect(sim.entries.first?.decision.ruleID == "deny")
        sim.processPath = "/usr/bin/curl"
        sim.hostname = "files.example.org"
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .ask, "the page says that it would ask")
        await model.alerts.refresh()
        for _ in 0..<100 { await Task.yield() }
        #expect(model.alerts.queue.pending.isEmpty, "no question among the real ones")
        #expect(model.store.rules.allSatisfy { model.store.metadata(for: $0.id).useCount == 0 })
        #expect(notifier.posted.isEmpty)
    }

    @Test("a link to a program is tried as the program")
    func aLinkIsTriedAsItsProgram() throws {
        let scratch = ScratchFolder("simulation-link")
        let folder = try scratch.directory()
        let link = folder.appendingPathComponent("curl")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/bin/curl")
        let model = AppGraph.testing()
        try model.store.add(askRule())
        model.simulation.processPath = link.path
        model.simulation.hostname = "example.com"
        model.simulation.simulate()
        #expect(model.simulation.entries.first?.decision.ruleID == "ask")
    }

    @Test("the person's own local ranges count as the local network, as the firewall counts them")
    func ownLocalRangesAreTheLocalNetwork() throws {
        let model = AppGraph.testing()
        try model.store.add(Rule(id: "lan", action: .deny, destination: Destination(.localNetwork)))
        model.store.settings.monitor.additionalLocalRanges = ["no range", "100.64.0.0/10"]
        model.simulation.address = "100.64.1.1"
        model.simulation.simulate()
        #expect(model.simulation.entries.first?.decision.ruleID == "lan")
    }

    @Test("a range of addresses is not tried as if it were a name, a single address is")
    func aRangeIsNotTried() throws {
        let model = AppGraph.testing()
        try model.store.add(Rule(id: "net", action: .deny, destination: Destination(.cidr, "10.0.0.0/8")))
        let sim = model.simulation
        sim.hostname = " 10.0.0.0/8"
        #expect(sim.siteProblem == "10.0.0.0/8 is a range of addresses. Enter a single address, for example 203.0.113.10.")
        #expect(!sim.canSimulate)
        sim.simulate()
        #expect(sim.entries.isEmpty && sim.problem == sim.siteProblem)
        sim.hostname = "10.1.2.3"
        #expect(sim.siteProblem == nil && sim.canSimulate)
        sim.simulate()
        #expect(sim.entries.first?.decision.ruleID == "net")
    }

    @Test("the answers follow the rules, the mode and the profile by themselves")
    func theAnswersFollowTheRules() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        sim.hostname = "example.com"
        sim.simulate()
        func answer() -> Action? { sim.entries.first?.decision.action }
        #expect(answer() == .ask)
        try model.store.add(domainRule(.deny, "example.com", id: "r1"))
        #expect(answer() == .deny)
        try model.store.repository.setEnabled(false, ruleIDs: ["r1"])
        #expect(answer() == .ask)
        model.store.mode = .silentAllow
        #expect(answer() == .allow)
        try model.store.addProfile(Profile(id: "p", name: "Work", mode: .silentDeny))
        model.store.activeProfileID = "p"
        #expect(answer() == .deny)
    }

    @Test("the answer names the list or the rule that decided, in the words of “Why?”")
    func theAnswerNamesWhatDecided() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        let list = try model.store.repository.addGroup(name: "Ads", isBlocklist: true)
        var entry = domainRule(.deny, "ads.example.com", id: "entry")
        entry.groupID = list.id
        try model.store.add(entry)
        let own = domainRule(.deny, "example.org", id: "own")
        try model.store.add(own)
        func why(_ site: String) -> String? {
            sim.hostname = site
            sim.simulate()
            return sim.entries.first?.why
        }
        #expect(why("cdn.ads.example.com") == "Blocked by the list “Ads”.\nEntry in the list: ads.example.com", "no rule of one's own is about it")
        #expect(why("example.org") == "Blocked by your rule: " + RuleSummary.describe(own))
        #expect(why("example.net") == "The choice for apps without a rule applies")
    }

    @Test("a made-up connection is the current user's, so a rule for that user decides it")
    func aMadeUpConnectionIsTheCurrentUsers() throws {
        let store = makeStore()
        var rule = domainRule(.deny, "example.com", id: "r1")
        rule.userID = 777
        try store.add(rule)
        let mine = Simulation(store: store, userID: 777)
        mine.simulate()
        #expect(mine.entries.first?.decision.action == .deny)
        let theirs = Simulation(store: store, userID: 778)
        theirs.simulate()
        #expect(theirs.entries.first?.decision.action == .ask)
    }

    @Test("a view that shows the answers is told when a rule changes them")
    func aViewIsToldWhenARuleChangesTheAnswers() throws {
        let model = AppGraph.testing()
        model.simulation.simulate()
        final class Told: @unchecked Sendable { var isTold = false }
        let told = Told()
        withObservationTracking {
            _ = model.simulation.entries
        } onChange: {
            told.isTold = true
        }
        try model.store.add(domainRule(.deny, "example.com", id: "r1"))
        #expect(told.isTold)
    }

    /// The owner tried yelp.com, chose Block, and Safari still opened it: the rule was only for the made-up app "Example".
    @Test("nobody has to know about a made-up app: it is any app at first, and Block holds for Safari too")
    func blockingHoldsForEveryApp() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        #expect(sim.appName == nil)
        sim.hostname = "https://www.yelp.example/biz"
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .ask)
        try sim.keep(.deny, forEveryApp: true)
        #expect(model.store.repository.myBlockedRules.count == 1, "the Blocking page shows it")
        sim.processPath = "/Applications/Safari.app/Contents/MacOS/Safari"
        sim.hostname = "www.yelp.example"
        sim.simulate()
        #expect(sim.appName == "Safari")
        #expect(sim.entries.map(\.decision.action) == [.deny, .deny])
    }

    @Test("a rule for one app leaves the others alone")
    func aRuleForOneAppLeavesTheOthersAlone() throws {
        let sim = AppGraph.testing().simulation
        sim.processPath = "/Applications/Safari.app/Contents/MacOS/Safari"
        sim.hostname = "example.com"
        sim.simulate()
        try sim.keep(.deny, forEveryApp: false)
        #expect(sim.entries.first?.decision.action == .deny)
        sim.processPath = ""
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .ask)
    }

    @Test("an address typed where the site goes is tried and kept as that address")
    func anAddressAsTheSiteBecomesAnAddressRule() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        sim.processPath = "/usr/bin/curl"
        sim.hostname = "192.0.2.5"
        try sim.keep(.deny, forEveryApp: false)
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .deny)
        #expect(sim.entries.first?.flow.remoteAddress == "192.0.2.5")
        sim.hostname = ""
        sim.simulate()
        #expect(sim.entries.first?.decision.ruleID == nil, "another address stays as it was")
    }

    @Test("a word that is no site becomes no rule")
    func noSiteNoRule() {
        let model = AppGraph.testing()
        model.simulation.hostname = "yelp"
        #expect(model.simulation.site == nil)
        #expect(throws: (any Error).self) { try model.simulation.keep(.deny, forEveryApp: true) }
        #expect(model.store.rules.isEmpty)
    }

    @Test("a made-up connection becomes a rule and is answered by it")
    func aMadeUpConnectionBecomesARule() throws {
        let sim = AppGraph.testing().simulation
        sim.hostname = "example.com"
        try sim.keep(.deny, forEveryApp: true)
        sim.simulate()
        #expect(sim.entries.first?.decision.action == .deny)
        sim.hostname = "other.example.org"
        sim.simulate()
        #expect(sim.entries.map(\.decision.action) == [.ask, .deny], "the newest first")
        #expect(sim.notice == "Tried 2 made-up connections. No real connection was touched.")
        sim.port = "x"
        sim.simulate()
        #expect(sim.notice == sim.portProblem)
        #expect(sim.entries.count == 2)
    }

    @Test("with nothing tried a change of the rules leaves the page empty, and taking the tries away empties it again")
    func withNothingTriedThePageIsEmpty() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        _ = try model.store.add(Rule(id: UUID().uuidString, action: .deny, destination: Destination(.domain, "example.com")))
        #expect(sim.entries.isEmpty)
        #expect(sim.notice == "Tried nothing yet. No real connection is ever touched.")
        sim.simulate()
        #expect(sim.entries.count == 1)
        sim.flows = []
        #expect(sim.entries.isEmpty)
    }

    @Test("a rule that knows the app by its developer's signature decides, as it does for a real connection")
    func aRuleBySignatureDecides() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        let signature = CodeSignatureInfo(identifier: "com.example.browser", teamIdentifier: "ABCDE12345")
        sim.readSignature = { $0 == "/Applications/Browser" ? signature : nil }
        var rule = domainRule(.deny, "example.com", id: "sig")
        rule.process = AppSubject(path: "/Applications/Browser", signature: signature).pattern(pathOnly: false)
        try model.store.add(rule)
        sim.processPath = "/Applications/Browser"
        sim.simulate()
        #expect(sim.entries.first?.decision.ruleID == "sig")
        sim.processPath = "/Applications/Other"
        sim.simulate()
        #expect(sim.entries.first?.decision.ruleID == nil, "another app is asked about")
        #expect(sim.entries.first?.decision.action == .ask)
    }

    @Test("an app from Apple is let through as the setting says, unless a rule decides or it runs other people's scripts")
    func anAppFromAppleIsLetThrough() throws {
        let model = AppGraph.testing()
        let sim = model.simulation
        sim.readSignature = { _ in CodeSignatureInfo(identifier: "com.apple.tool", appleSigned: true, platformBinary: true) }
        for path in ["/usr/bin/curl", "/usr/libexec/tool"] {
            sim.processPath = path
            sim.simulate()
        }
        #expect(sim.entries.map(\.decision.action) == [.allow, .ask], "curl does what any script tells it")
        #expect(sim.entries.map(\.allowedAsApple) == [true, false])
        model.store.settings.general.allowApplePrograms = false
        #expect(sim.entries.map(\.decision.action) == [.ask, .ask])
        model.store.settings.general.allowApplePrograms = true
        try model.store.add(domainRule(.deny, "example.com", id: "no"))
        #expect(sim.entries.map(\.decision.action) == [.deny, .deny])
    }
}
