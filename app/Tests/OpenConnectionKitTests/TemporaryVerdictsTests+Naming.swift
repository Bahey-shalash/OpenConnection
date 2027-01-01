import Foundation
import PolicyCore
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
    private func signedGraph() -> AppGraph {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.verdicts.readSignature = { Self.signatures[$0] }
        return graph
    }
    private func connection(_ graph: AppGraph, via: String? = nil) -> MonitorConnection {
        MonitorConnection(
            id: "c", processPath: Self.program, host: "mail.example.com", remoteAddress: "203.0.113.4", remotePort: 443, firstSeen: graph.store.now,
            via: via)
    }

    /// What the engine answers for the app's connection when the filter says `identifier` of its signature, or nothing at all.
    private func answer(_ graph: AppGraph, reported: Bool) throws -> Action {
        func identity(_ path: String) -> ProcessIdentity {
            let signature = reported ? Self.signatures[path] : nil
            return ProcessIdentity(
                path: path, codeIdentifier: signature?.identifier, teamIdentifier: signature?.teamIdentifier, signatureTrusted: signature.map { _ in true })
        }
        var engine = try PolicyEngine(policy: graph.store.configuration.policy(forProfile: nil))
        var flow = Flow(
            id: "f", process: identity(Self.program), userID: getuid(), direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.4",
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
        let rule = try #require(graph.store.rules.individual.last)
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

    @Test("a verdict chosen again takes the place of the one before")
    func aSignedVerdictDoesNotPileUp() throws {
        let graph = signedGraph()
        let row = connection(graph)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .allow, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.store.rules.individual.count == 1)
    }
}
