import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// How the rule of a verdict names its program, and that the rest of the app knows it under that name.
extension TemporaryVerdictsTests {
    private static let program = "/Applications/Signed.app/Contents/MacOS/Signed"
    private static let helper = "/opt/tools/signed-helper"
    private static let signatures = [
        program: CodeSignatureInfo(identifier: "com.example.signed", teamIdentifier: "ABCDE12345"),
        helper: CodeSignatureInfo(identifier: "com.example.helper", teamIdentifier: "ABCDE12345")
    ]
    private static func signed(_ identifier: String) -> IdentityPattern {
        IdentityPattern(codeIdentifier: identifier, teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
    }
    /// - Parameter seen: whether the filter reported the signature of the app and its helper each time. nil: neither has connected yet.
    private func signedGraph(seen: Bool? = nil, varies: Bool = false) -> AppGraph {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.verdicts.readSignature = { Self.signatures[$0] }
        if let seen {
            for (path, signature) in Self.signatures {
                graph.store.repository.seenPrograms[path] = .seen(path, as: seen ? signature : nil, varies: varies ? true : nil)
            }
        }
        return graph
    }
    private func connection(_ graph: AppGraph, via: String? = nil, from path: String = Self.program) -> MonitorConnection {
        MonitorConnection(
            id: "c", processPath: path, host: "mail.example.com", remoteAddress: "203.0.113.4", remotePort: 443, firstSeen: graph.store.now,
            via: via)
    }

    /// What the engine answers for the app's connection when the filter says `identifier` of its signature, or nothing at all.
    private func answer(_ graph: AppGraph, reported: Bool, from program: String = Self.program) throws -> Action {
        func identity(_ path: String) -> ProcessIdentity {
            let signature = reported ? Self.signatures[path == program ? Self.program : path] : nil
            return ProcessIdentity(
                path: path, codeIdentifier: signature?.identifier, teamIdentifier: signature?.teamIdentifier, signatureTrusted: signature.map { _ in true })
        }
        var engine = try PolicyEngine(policy: graph.store.configuration.policy(forProfile: nil))
        var flow = Flow(
            id: "f", process: identity(program), userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.4",
            remotePort: 443, timestamp: graph.store.now)
        flow.verifiedHostnames = ["mail.example.com"]
        flow.helper = identity(Self.helper)
        return engine.evaluate(flow).action
    }
    /// A rule as an answered question writes it, from what the filter reported.
    private func question(_ graph: AppGraph, _ action: Action) throws -> Rule {
        var rule = Rule(id: UUID().uuidString, action: action, priority: RulePriority.regular, destination: Destination(.host, "mail.example.com"))
        rule.process = Self.signed("com.example.signed")
        return try graph.store.repository.add(rule, approved: true)
    }

    // The file on disk says who signed it. The filter says it too only when it could check the running program.
    @Test("a block holds whether or not the filter passes the signature on", arguments: [VerdictDuration.fiveMinutes, .permanent])
    func aBlockHoldsWithoutTheSignature(duration: VerdictDuration) throws {
        let graph = signedGraph()
        let row = connection(graph, via: Self.helper)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .host, title: "mail.example.com", via: Self.helper, duration: duration))
        let rule = try #require(graph.store.rules.firsts.last)
        #expect(rule.process == IdentityPattern(path: Self.program) && rule.helper == IdentityPattern(path: Self.helper))
        #expect(try answer(graph, reported: false) == .deny)
        #expect(try answer(graph, reported: true) == .deny)
    }

    @Test("a block beats an allow by signature however the filter reports the app", arguments: [VerdictDuration.fiveMinutes, .permanent])
    func aBlockBeatsAnAllowBySignature(duration: VerdictDuration) throws {
        let graph = signedGraph()
        _ = try question(graph, .allow)
        #expect(graph.verdicts.apply(action: .deny, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: duration))
        #expect(try answer(graph, reported: false) == .deny)
        #expect(try answer(graph, reported: true) == .deny)
    }

    @Test("a block keeps holding when the app is blocked again and was allowed by signature in between")
    func aWorkingBlockByPathIsKept() throws {
        let graph = signedGraph()
        #expect(graph.verdicts.apply(action: .deny, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: .permanent))
        _ = try question(graph, .allow)
        #expect(graph.verdicts.apply(action: .deny, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: .permanent))
        #expect(try answer(graph, reported: false) == .deny)
        #expect(try answer(graph, reported: true) == .deny)
    }

    @Test("\"Block for This App\" in History does not make do with a rule by signature")
    func historysBlockDoesNotRestOnASignature() throws {
        let graph = signedGraph()
        _ = try question(graph, .deny)
        let record = DestinationRecord(
            key: DestinationRecord.key(process: Self.program, destination: "mail.example.com"), processPath: Self.program, destination: "mail.example.com",
            firstSeen: graph.store.now, lastSeen: graph.store.now)
        try graph.store.repository.blockForProgram(record) { Self.signatures[$0] }
        #expect(try answer(graph, reported: false) == .deny)
    }

    // The page knows the signature from the file, and the filter may not have been able to check it.
    @Test("the Apps page blocks and allows an app by how the filter recognised it", arguments: [true, false])
    func theAppsPageNamesAnAppAsTheFilterDoes(reported: Bool) async throws {
        let graph = signedGraph(seen: reported)
        graph.controls.operationMode = .interactive
        let page = graph.appsScreen
        page.readSignature = { Self.signatures[$0] }
        _ = page.show(app: Self.program)
        await page.evaluate(showing: nil)
        for (access, action) in [(AppAccess.block, Action.deny), (.allow, .allow)] {
            page.setAccess(access, for: Self.program)
            #expect(page.problem == nil)
            let rule = try #require(graph.store.rules.firsts.last)
            #expect(rule.process == (reported && access == .allow ? Self.signed("com.example.signed") : IdentityPattern(path: Self.program)))
            #expect(try answer(graph, reported: reported) == action)
            await page.evaluate(showing: nil)
            #expect(page.standings[Self.program]?.access == access)
        }
    }

    @Test("\"End Block\" knows a rule that names the app by its signature")
    func aSignedRuleIsStillFound() throws {
        let graph = signedGraph()
        var rule = Rule(id: TemporaryVerdicts.originPrefix + "signed", action: .deny, priority: RulePriority.high)
        rule.process = Self.signed("com.example.signed")
        rule.lifetime = Lifetime(.untilDate, deadline: graph.store.now.addingTimeInterval(TemporaryVerdicts.duration))
        _ = try graph.store.repository.add(rule, approved: true)
        #expect(graph.verdicts.block(of: Self.program) != nil)
        #expect(graph.verdicts.block(of: Self.helper) == nil)
    }

    // Asked for every row of the panel, again and again while a timer runs, and reading a signature takes the main thread.
    @Test("asking whether an app is blocked for now reads no signature for rules that no click made")
    func askingAboutABlockReadsNoSignature() throws {
        let graph = signedGraph()
        var rule = Rule(id: UUID().uuidString, action: .deny, priority: RulePriority.regular)
        rule.process = Self.signed("com.example.signed")
        _ = try graph.store.repository.add(rule, approved: true)
        var reads = 0
        graph.verdicts.readSignature = {
            reads += 1
            return Self.signatures[$0]
        }
        #expect(graph.verdicts.block(of: Self.program) == nil)
        #expect(reads == 0)
    }

    @Test("a verdict chosen again takes the place of the one before")
    func aSignedVerdictDoesNotPileUp() throws {
        let graph = signedGraph()
        let row = connection(graph)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .allow, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.store.rules.firsts.count == 1 && graph.store.rules.count == 2)
    }

    @Test(
        "a block holds the app that is updated in place, and goes with it to another folder",
        arguments: [VerdictDuration.fiveMinutes, .permanent], [true, nil])
    func aBlockIsByPathAndBySignature(duration: VerdictDuration, seen: Bool?) throws {
        let graph = signedGraph(seen: seen)
        let row = connection(graph, via: Self.helper)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .host, title: "mail.example.com", via: Self.helper, duration: duration))
        let rule = try #require(graph.store.rules.individual.last)
        #expect(rule.process == Self.signed("com.example.signed") && rule.helper == Self.signed("com.example.helper"))
        #expect(graph.store.rules.firsts.count == 1, "shown as one")
        #expect(try answer(graph, reported: true) == .deny)
        #expect(try answer(graph, reported: false) == .deny)
        #expect(try answer(graph, reported: true, from: "/Applications/Old/Signed.app/Contents/MacOS/Signed") == .deny)
        graph.store.settings.alert.preferPathBasedRules = true
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: duration))
        #expect(graph.store.rules.individual.last?.process == IdentityPattern(path: Self.program), "the setting wins")
    }

    // Without a question: the path alone would let through whatever stands there.
    @Test(
        "an app that has not connected yet is allowed by its signature, and no other program at its path",
        arguments: [VerdictDuration.fiveMinutes, .permanent])
    func anAllowIsNotForWhateverStandsThere(duration: VerdictDuration) throws {
        let graph = signedGraph()
        #expect(graph.verdicts.apply(action: .allow, connections: [connection(graph)], level: .process, title: "Signed", duration: duration))
        #expect(try answer(graph, reported: true) == .allow)
        #expect(try answer(graph, reported: false) != .allow)
    }

    @Test("an app that was updated in place is allowed also once the filter can check it again", arguments: [VerdictDuration.fiveMinutes, .permanent])
    func anAllowLiftsWhatWouldBlockLater(duration: VerdictDuration) throws {
        let graph = signedGraph(seen: false)
        graph.verdicts.isIntact = { _ in true }
        _ = try question(graph, .deny)
        #expect(graph.verdicts.apply(action: .allow, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: duration))
        #expect(try answer(graph, reported: false) == .allow)
        #expect(try answer(graph, reported: true) == .allow)
    }
}

/// The two rules of a choice, and what is told about a program from how the filter saw it.
extension TemporaryVerdictsTests {
    @Test("a verdict takes back both rules of the one before, and Undo brings both back")
    func aPairIsReplacedAndUndoneAsOne() throws {
        let graph = signedGraph(seen: true)
        let row = connection(graph)
        func make(_ action: Action) {
            graph.history.perform("Choice") {
                _ = graph.verdicts.apply(action: action, connections: [row], level: .process, title: "Signed", duration: .permanent)
            }
        }
        make(.deny)
        let blocked = Array(graph.store.rules)
        make(.allow)
        #expect(graph.store.rules.map(\.action) == [.allow])
        graph.history.undo()
        #expect(Array(graph.store.rules) == blocked && blocked.count == 2)
        graph.history.undo()
        #expect(graph.store.rules.isEmpty)
    }

    @Test(
        "where the filter reports the app with its signature and without, a block and an allow hold both ways",
        arguments: [VerdictDuration.fiveMinutes, .permanent], [Action.allow, .deny])
    func aVerdictHoldsBothWaysForAnAppThatVaries(duration: VerdictDuration, action: Action) throws {
        let graph = signedGraph(seen: true, varies: true)
        _ = try question(graph, action == .allow ? .deny : .allow)
        #expect(graph.verdicts.apply(action: action, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: duration))
        #expect(try answer(graph, reported: true) == action)
        #expect(try answer(graph, reported: false) == action)
    }

    @Test("an app that got through only by its signature is not called allowed when the filter cannot check it")
    func standingFollowsTheFilter() throws {
        for seen in [true, false, nil] {
            let graph = signedGraph(seen: seen)
            _ = try question(graph, .allow)
            var blocked = connection(graph)
            blocked.lastSeen = graph.store.now.addingTimeInterval(1)
            #expect(graph.verdicts.standing(of: blocked) == (seen == false ? .blocked(listed: false) : .allowed(nil)))
        }
    }

    @Test(
        "over a block of the highest rank by signature, a verdict with an end holds both ways, shows once and ends as one",
        arguments: [true, false, nil])
    func aTimedVerdictOverASignedBlockHoldsBothWays(seen: Bool?) throws {
        let graph = signedGraph(seen: seen == nil ? nil : true, varies: seen == false)
        let repository = graph.store.repository
        var block = Rule(id: "page", action: .deny, priority: RulePriority.extraHigh)
        block.process = Self.signed("com.example.signed")
        try repository.add(block, approved: true)
        let row = connection(graph)
        for action in [Action.allow, .deny, .allow] {
            #expect(graph.verdicts.apply(action: action, connections: [row], level: .process, title: "Signed", duration: .fiveMinutes))
            #expect(try answer(graph, reported: true) == action)
            // Allowed by its signature, the app has to show it.
            if seen == false || action == .deny { #expect(try answer(graph, reported: false) == action) }
            #expect(graph.verdicts.active.map(\.action) == [action])
        }
        graph.verdicts.cancel(try #require(graph.verdicts.active.first?.id))
        #expect(repository.rules.map(\.id) == ["page"])
    }

    @Test("allowing a copy that only claims the signature leaves the real app's block alone", arguments: [true, false])
    func aClaimedSignatureTakesNoBlockAway(selfMade: Bool) throws {
        let graph = signedGraph(seen: true)
        _ = try question(graph, .deny)
        let copy = "/Users/someone/Downloads/Signed"
        var claimed = Self.signatures[Self.program]
        claimed?.adHoc = selfMade
        graph.verdicts.readSignature = { _ in claimed }
        graph.verdicts.isIntact = { _ in false }
        if !selfMade { graph.store.repository.seenPrograms[copy] = .seen(copy, as: nil) }
        let row = connection(graph, from: copy)
        #expect(graph.verdicts.apply(action: .allow, connections: [row], level: .host, title: "mail.example.com", duration: .permanent))
        #expect(try answer(graph, reported: true) == .deny)
        #expect(try answer(graph, reported: false, from: copy) == .allow)
    }

    @Test("History blocks by path and by signature, and its opposite takes both away again")
    func historyBlocksByPathAndBySignature() throws {
        let graph = signedGraph(seen: true)
        let repository = graph.store.repository
        let record = DestinationRecord(
            key: DestinationRecord.key(process: Self.program, destination: "mail.example.com"), processPath: Self.program, destination: "mail.example.com",
            firstSeen: graph.store.now, lastSeen: graph.store.now)
        let block = try repository.blockForProgram(record)
        #expect(repository.rules.map(\.process) == [IdentityPattern(path: Self.program), Self.signed("com.example.signed")])
        let rules = Array(repository.rules)
        #expect(try repository.blockForProgram(record).id == block.id && Array(repository.rules) == rules)
        #expect(repository.status(of: record).kind == .blocked)
        #expect(repository.isOnly(block, about: record))
        try repository.allow(record, inProfile: nil)
        #expect(repository.status(of: record).kind == .allowed && repository.rules.count == 1)
        repository.seenPrograms[Self.program]?.varies = true
        try repository.blockForProgram(record)
        #expect(try answer(graph, reported: true) == .deny)
        #expect(try answer(graph, reported: false) == .deny)
    }

    @Test("what a row asks each time it is drawn reads no file for an app the filter has seen")
    func drawingARowReadsNoFile() throws {
        let graph = signedGraph(seen: true)
        _ = try question(graph, .deny)
        var reads = 0
        graph.verdicts.readSignature = { _ in
            reads += 1
            return nil
        }
        _ = graph.verdicts.standing(of: connection(graph, via: Self.helper))
        _ = graph.verdicts.block(of: Self.program)
        #expect(reads == 0)
    }

    /// In a group of the person's own, where no verdict takes it away.
    private func opposing(_ graph: AppGraph, _ action: Action, priority: Int) throws {
        var rule = try question(graph, action)
        rule.groupID = try graph.store.repository.addGroup(name: "Mine", isBlocklist: false).id
        rule.priority = priority
        try graph.store.repository.update(rule)
    }

    @Test("allowing twice what a rule by signature blocks leaves one rule", arguments: [RulePriority.regular, RulePriority.extraHigh])
    func anAllowMadeTwiceIsOneRule(priority: Int) throws {
        let graph = signedGraph()
        try opposing(graph, .deny, priority: priority)
        for _ in 0..<3 {
            graph.verdicts.apply(action: .allow, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: .permanent)
            #expect(graph.store.rules.firsts.count == 2)
        }
    }

    @Test("a block over an allow by signature of the highest rank holds both ways")
    func aBlockOverASignedAllowHoldsBothWays() throws {
        let graph = signedGraph()
        try opposing(graph, .allow, priority: RulePriority.extraHigh)
        for _ in 0..<2 {
            #expect(graph.verdicts.apply(action: .deny, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: .permanent))
            #expect(try answer(graph, reported: true) == .deny)
            #expect(try answer(graph, reported: false) == .deny)
            #expect(graph.store.rules.individual.count == 3)
        }
    }

    @Test("a block that cannot win everywhere says so, and the one by path that held is kept")
    func aBlockThatCannotWinGivesNothingUp() throws {
        let graph = signedGraph()
        func block() -> Bool {
            graph.verdicts.apply(action: .deny, connections: [connection(graph)], level: .host, title: "mail.example.com", duration: .permanent)
        }
        #expect(block())
        try opposing(graph, .allow, priority: RulePriority.extraHigh)
        var narrow = try #require(graph.store.rules.individual.last)
        (narrow.id, narrow.ports, narrow.transport) = ("narrow", [PortRange(8443)], .tcp)
        _ = try graph.store.repository.add(narrow, approved: true)
        #expect(!block())
        #expect(try answer(graph, reported: false) == .deny)
    }
}
