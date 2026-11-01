import Foundation
import Testing
@testable import PolicyCore

/// The list and identity shapes the `.lsrules` import adds to the model, as the engine sees them: lists of names, simulator code IDs,
/// known and unknown executable classes and the validation of the new shapes.
extension PolicyEngineTests {
    @Test("list and identity shapes work in the active matcher")
    func listAndIdentityShapesWorkInTheActiveMatcher() throws {
        let text = """
            {"rules": [
              {"process": "any", "remote-hosts": ["a.example", "b.example"], "action": "deny"},
              {"process": "any", "remote-hosts": "a.example", "action": "allow"},
              {"process": "identifier.TEAM123456/com.example.app", "remote-domains": ["x.example", "y.example"], "action": "allow"},
              {"process": "any", "remote-domains": "y.example", "action": "deny", "direction": "incoming"}
            ]}
            """
        let result = try LSRulesFixture.importText(text)
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group]))
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["b.example"])).action == .deny)
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["a.example"])).action == .allow, "a shorter list wins over a longer list")
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["c.example"])).action == .ask)

        var app = ProcessIdentity(path: "/Applications/App.app/Contents/MacOS/App")
        app.teamIdentifier = "TEAM123456"
        app.codeIdentifier = "com.example.app"
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: app)).action == .allow)
        var impostor = app
        impostor.teamIdentifier = "OTHER00000"
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: impostor)).action == .ask)
        #expect(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: ProcessIdentity(path: "/x"))).action == .ask)
    }

    @Test("a simulator code ID is distinct from the real one")
    func simulatorCodeIDIsDistinctFromTheRealOne() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "identifier.APPLE/com.apple.Safari/simulator", "remote": "any", "action": "deny"}]}"#)
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        var simulated = ProcessIdentity(path: "/sim/Safari")
        simulated.combinedIdentifier = "APPLE/com.apple.Safari/simulator"
        var real = ProcessIdentity(path: "/Applications/Safari.app/Contents/MacOS/Safari")
        real.teamIdentifier = "APPLE"
        real.codeIdentifier = "com.apple.Safari"
        #expect(engine.evaluate(LSRulesFixture.flow(process: simulated)).action == .deny)
        #expect(engine.evaluate(LSRulesFixture.flow(process: real)).action == .allow)
    }

    @Test("known executable classes resolve what unknown classes cannot")
    func knownExecutableClassesResolveWhatUnknownClassesCannot() throws {
        func decision(patternA: IdentityPattern, patternB: IdentityPattern) throws -> Decision {
            var a = Rule(id: "a", action: .allow)
            a.process = patternA
            var b = Rule(id: "b", action: .deny)
            b.process = patternB
            var process = ProcessIdentity(path: "/Applications/App.app/Contents/MacOS/App")
            process.teamIdentifier = "T"
            process.codeIdentifier = "C"
            var engine = try PolicyEngine(policy: Policy(rules: [a, b]))
            return engine.evaluate(LSRulesFixture.flow(process: process))
        }
        func known(_ property: String) -> IdentityPattern {
            var p = IdentityPattern()
            p.identifyingProperty = property
            return p
        }
        let path = known("/Applications/App.app/Contents/MacOS/App")
        let codeID = known("identifier.T/C")
        let resolved = try decision(patternA: path, patternB: codeID)
        #expect(resolved.selectionStatus != .unresolved, "\(resolved)")
        let flipped = try decision(patternA: codeID, patternB: path)
        #expect((resolved.action == .allow) == (flipped.action == .deny), "the outcome follows the pattern class, not the input order")
        let unknown = try decision(
            patternA: IdentityPattern(path: "/Applications/App.app/Contents/MacOS/App"), patternB: IdentityPattern(codeIdentifier: "C", teamIdentifier: "T"))
        #expect(unknown.selectionStatus == .unresolved, "without a class the engine still refuses to guess")
    }

    /// A rule the engine must refuse, with the sentence that says why.
    struct InvalidShape: Sendable, CustomTestStringConvertible {
        let label: String
        let rule: Rule
        var testDescription: String { label }

        init(_ label: String, _ configure: (inout Rule) -> Void) {
            self.label = label
            var rule = Rule(id: "r", action: .allow)
            configure(&rule)
            self.rule = rule
        }
    }

    @Test(
        "the engine refuses the new shapes when they are inconsistent",
        arguments: [
            InvalidShape("a host with both a value and a list") {
                var d = Destination(.host, "a.example")
                d.values = ["b.example"]
                $0.destination = d
            },
            InvalidShape("an empty host list") {
                var d = Destination(.host)
                d.values = []
                $0.destination = d
            },
            InvalidShape("a host list with a bad host") {
                var d = Destination(.host)
                d.values = ["ok.example", "bad host"]
                $0.destination = d
            },
            InvalidShape("an address range written backwards") {
                var d = Destination(.ip)
                d.values = ["10.0.0.9-10.0.0.1"]
                $0.destination = d
            },
            InvalidShape("an empty address list") {
                var d = Destination(.ip)
                d.values = []
                $0.destination = d
            },
            InvalidShape("a CIDR with both a value and a list") {
                var d = Destination(.cidr, "10.0.0.0/8")
                d.values = ["10.0.0.0/8"]
                $0.destination = d
            },
            InvalidShape("a relative identifying property") {
                var p = IdentityPattern()
                p.identifyingProperty = "relative"
                $0.process = p
            },
            InvalidShape("another transport with a protocol number of TCP") {
                $0.transport = .other
                $0.protocolNumber = 6
            },
            InvalidShape("TCP with the protocol number of UDP") {
                $0.transport = .tcp
                $0.protocolNumber = 17
            },
            InvalidShape("protocol number 0") { $0.protocolNumber = 0 },
            InvalidShape("protocol number 256") { $0.protocolNumber = 256 }
        ])
    func engineRefusesTheNewShapesWhenTheyAreInconsistent(shape: InvalidShape) {
        #expect(throws: (any Error).self) { try PolicyEngine(policy: Policy(rules: [shape.rule])) }
    }

    @Test("the engine accepts TCP with its own protocol number")
    func engineAcceptsTCPWithItsOwnProtocolNumber() {
        var r = Rule(id: "ok", action: .allow)
        r.transport = .tcp
        r.protocolNumber = 6
        #expect(throws: Never.self) { try PolicyEngine(policy: Policy(rules: [r])) }
    }
}
