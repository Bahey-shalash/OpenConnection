import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// Which programs a rule made from an alert covers: the ones the alert named and no others.
extension AlertRuleBuilderTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let terminal = ProcessIdentity(
        path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", codeIdentifier: "com.apple.Terminal", instanceID: "terminal")

    private func flow(_ process: ProcessIdentity, via helper: ProcessIdentity? = nil) -> Flow {
        var flow = Flow(
            id: "flow", process: process, userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.7", remotePort: 443,
            timestamp: Self.now)
        flow.verifiedHostnames = ["files.example.org"]
        flow.helper = helper
        return flow
    }
    /// The rule an "allow, any server, forever" answer to `flow`'s alert saves.
    private func rule(for flow: Flow, pathOnly: Bool = false, everyHelper: Bool = false) throws -> Rule {
        let prompt = Prompt(token: UUID(), flow: flow, principal: AgentPrincipal(userID: 501, sessionID: "s"), ruleID: nil, hideFromMonitor: false)
        var choice = AlertChoice()
        choice.lifetime = .forever
        choice.scope = .anyServer
        choice.portDetail = .anyPortAndProtocol
        return try #require(
            try AlertRuleBuilder.rule(
                for: AlertRequest(prompt: prompt), action: .allow, choice: choice, activeProfileID: nil, now: Self.now, pathOnly: pathOnly,
                everyHelper: everyHelper))
    }
    private func covers(_ rule: Rule, _ flow: Flow) throws -> Bool {
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        return engine.evaluate(flow).action == .allow
    }

    @Test("without a developer team the rule holds the path too, so a copy with the same identifier elsewhere is not covered")
    func programWithoutTeamIsHeldToItsPath() throws {
        let asked = flow(ProcessIdentity(path: "/opt/tools/sync", codeIdentifier: "sync"))
        let rule = try rule(for: asked)
        #expect(rule.process == IdentityPattern(path: "/opt/tools/sync", codeIdentifier: "sync"))
        #expect(try covers(rule, asked))
        #expect(try !covers(rule, flow(ProcessIdentity(path: "/tmp/sync", codeIdentifier: "sync"))), "anyone can sign with this identifier")
        #expect(try !covers(rule, flow(ProcessIdentity(path: "/opt/tools/sync", codeIdentifier: "other"))), "another program at the same path")
    }

    @Test("a developer's program keeps its rule when it moves")
    func programWithTeamIsNotHeldToItsPath() throws {
        let program = ProcessIdentity(
            path: "/Applications/A.app/Contents/MacOS/A", codeIdentifier: "com.example.a", teamIdentifier: "ABCDE12345", signatureTrusted: true)
        let rule = try rule(for: flow(program))
        #expect(rule.process == IdentityPattern(codeIdentifier: "com.example.a", teamIdentifier: "ABCDE12345", requireTrustedSignature: true))
        var moved = program
        moved.path = "/Users/me/Applications/A.app/Contents/MacOS/A"
        #expect(try covers(rule, flow(moved)))
    }

    @Test("allowing one tool under an app allows neither the other tools nor the app itself")
    func helperIsNamed() throws {
        let asked = flow(Self.terminal, via: ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl"))
        let rule = try rule(for: asked)
        #expect(rule.helper == IdentityPattern(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl"))
        #expect(try covers(rule, asked), "the same connection must not ask again")
        #expect(try !covers(rule, flow(Self.terminal, via: ProcessIdentity(path: "/usr/bin/git", codeIdentifier: "com.apple.git"))))
        #expect(try !covers(rule, flow(Self.terminal)))
    }

    @Test("a developer's helper is known by its signature, so an update that moves it does not ask again")
    func signedHelperFollowsItsSignature() throws {
        func helper(_ version: String) -> ProcessIdentity {
            ProcessIdentity(
                path: "/Applications/B.app/Contents/Frameworks/Versions/\(version)/B Helper", codeIdentifier: "com.example.b.helper",
                teamIdentifier: "ABCDE12345", signatureTrusted: true)
        }
        let app = ProcessIdentity(
            path: "/Applications/B.app/Contents/MacOS/B", codeIdentifier: "com.example.b", teamIdentifier: "ABCDE12345", signatureTrusted: true)
        let rule = try rule(for: flow(app, via: helper("1")))
        #expect(try covers(rule, flow(app, via: helper("2"))))
    }

    @Test("path-based rules name app and helper by path alone")
    func pathOnlyAppliesToTheHelper() throws {
        let rule = try rule(for: flow(Self.terminal, via: ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl")), pathOnly: true)
        #expect(rule.process == IdentityPattern(path: Self.terminal.path))
        #expect(rule.helper == IdentityPattern(path: "/usr/bin/curl"))
    }

    @Test("a rule about the whole app names no helper")
    func everyHelperLeavesTheHelperOut() throws {
        let rule = try rule(for: flow(Self.terminal, via: ProcessIdentity(path: "/usr/bin/curl")), everyHelper: true)
        #expect(rule.helper == nil)
        #expect(try covers(rule, flow(Self.terminal, via: ProcessIdentity(path: "/usr/bin/git"))))
    }
}
