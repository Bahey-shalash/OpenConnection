import Foundation
import XCTest
@testable import PolicyCore

final class LSRulesEngineIntegrationTests: XCTestCase {
    func testListAndIdentityShapesWorkInTheActiveMatcher() throws {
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
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["b.example"])).action, .deny)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["a.example"])).action, .allow, "a shorter list wins over a longer list")
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["c.example"])).action, .ask)

        var app = ProcessIdentity(path: "/Applications/App.app/Contents/MacOS/App")
        app.teamIdentifier = "TEAM123456"
        app.codeIdentifier = "com.example.app"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: app)).action, .allow)
        var impostor = app
        impostor.teamIdentifier = "OTHER00000"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: impostor)).action, .ask)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(names: ["www.y.example"], process: ProcessIdentity(path: "/x"))).action, .ask)
    }

    func testSimulatorCodeIDsAreDistinct() throws {
        let result = try LSRulesFixture.importText(
            #"{"rules": [{"process": "identifier.APPLE/com.apple.Safari/simulator", "remote": "any", "action": "deny"}]}"#)
        var engine = try PolicyEngine(policy: Policy(rules: result.rules, groups: [result.group], mode: .silentAllow))
        var simulated = ProcessIdentity(path: "/sim/Safari")
        simulated.combinedIdentifier = "APPLE/com.apple.Safari/simulator"
        var real = ProcessIdentity(path: "/Applications/Safari.app/Contents/MacOS/Safari")
        real.teamIdentifier = "APPLE"
        real.codeIdentifier = "com.apple.Safari"
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(process: simulated)).action, .deny)
        XCTAssertEqual(engine.evaluate(LSRulesFixture.flow(process: real)).action, .allow)
    }

    func testKnownExecutableClassesResolveWhatUnknownClassesCannot() throws {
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
        XCTAssertNotEqual(resolved.selectionStatus, .unresolved, "\(resolved)")
        let flipped = try decision(patternA: codeID, patternB: path)
        XCTAssertEqual(resolved.action == .allow, flipped.action == .deny, "the outcome follows the pattern class, not the input order")
        let unknown = try decision(
            patternA: IdentityPattern(path: "/Applications/App.app/Contents/MacOS/App"), patternB: IdentityPattern(codeIdentifier: "C", teamIdentifier: "T"))
        XCTAssertEqual(unknown.selectionStatus, .unresolved, "without a class the engine still refuses to guess")
    }

    func testModelValidationOfTheNewShapes() throws {
        func rejects(_ configure: (inout Rule) -> Void, file: StaticString = #filePath, line: UInt = #line) {
            var rule = Rule(id: "r", action: .allow)
            configure(&rule)
            XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [rule])), file: file, line: line)
        }
        rejects {
            $0.destination = {
                var d = Destination(.host, "a.example")
                d.values = ["b.example"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.host)
                d.values = []
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.host)
                d.values = ["ok.example", "bad host"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.ip)
                d.values = ["10.0.0.9-10.0.0.1"]
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.ip)
                d.values = []
                return d
            }()
        }
        rejects {
            $0.destination = {
                var d = Destination(.cidr, "10.0.0.0/8")
                d.values = ["10.0.0.0/8"]
                return d
            }()
        }
        rejects {
            $0.process = {
                var p = IdentityPattern()
                p.identifyingProperty = "relative"
                return p
            }()
        }
        rejects {
            $0.transport = .other
            $0.protocolNumber = 6
        }
        rejects {
            $0.transport = .tcp
            $0.protocolNumber = 17
        }
        rejects { $0.protocolNumber = 0 }
        rejects { $0.protocolNumber = 256 }
        XCTAssertNoThrow(
            try PolicyEngine(
                policy: Policy(rules: [
                    {
                        var r = Rule(id: "ok", action: .allow)
                        r.transport = .tcp
                        r.protocolNumber = 6
                        return r
                    }()
                ])))
    }
}
