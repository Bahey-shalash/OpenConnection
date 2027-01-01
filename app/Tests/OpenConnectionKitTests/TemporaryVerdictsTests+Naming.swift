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

    @Test("a verdict names a signed app and its helper by their signature, unless the setting says by location", arguments: [false, true])
    func aVerdictNamesAnAppAsTheAppsPageDoes(byLocation: Bool) throws {
        let graph = signedGraph()
        graph.store.repository.settings.alert.preferPathBasedRules = byLocation
        let row = connection(graph, via: Self.helper)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .host, title: "mail.example.com", via: Self.helper, duration: .permanent))
        let rule = try #require(graph.store.rules.individual.last)
        #expect(rule.process == (byLocation ? IdentityPattern(path: Self.program) : Self.signed("com.example.signed")))
        #expect(rule.helper == (byLocation ? IdentityPattern(path: Self.helper) : Self.signed("com.example.helper")))
    }

    @Test("\"End Block\" and the note \"Allowed\" know a rule that names the app by its signature")
    func aSignedRuleIsStillFound() throws {
        let graph = signedGraph()
        #expect(graph.verdicts.denyTemporarily(processPath: Self.program))
        #expect(graph.verdicts.block(of: Self.program) != nil)
        graph.verdicts.cancel(try #require(graph.verdicts.block(of: Self.program)).id)
        let row = connection(graph)
        #expect(graph.verdicts.allowTemporarily(connection: row))
        #expect(graph.verdicts.allowance(for: row, listed: false) != nil)
    }

    @Test("a verdict chosen again under the signature takes the place of the one before")
    func aSignedVerdictDoesNotPileUp() throws {
        let graph = signedGraph()
        let row = connection(graph)
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .allow, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.verdicts.apply(action: .deny, connections: [row], level: .process, title: "Signed", duration: .permanent))
        #expect(graph.store.rules.individual.count == 1)
    }
}
