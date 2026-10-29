import Foundation
import XCTest
@testable import PolicyCore

/// `PolicyValidator` (SRP-CORE-03): validation without an engine, and one compiled policy that the engine and the DNS matcher share.
final class PolicyValidatorTests: XCTestCase {
    static let curl = ProcessIdentity(path: "/usr/bin/curl", signatureTrusted: true, instanceID: "pid-curl")

    func testItRejectsWhatTheEngineRejectsWithTheSameMessage() {
        var unknownGroup = Rule(id: "g", action: .deny)
        unknownGroup.groupID = "missing"
        var badPriority = Rule(id: "p", action: .deny)
        badPriority.priority = Int(Int32.max) + 1
        var scopedEntry = Rule(id: "s", action: .deny, destination: Destination(.domain, "ads.example"))
        scopedEntry.groupID = "list"
        scopedEntry.ports = [PortRange(443)]
        let invalid: [Policy] = [
            Policy(rules: [Rule(id: "a", action: .deny), Rule(id: "a", action: .allow)]),
            Policy(rules: [unknownGroup]),
            Policy(rules: [Rule(id: "h", action: .deny, destination: Destination(.host, "bad host"))]),
            Policy(rules: [badPriority]),
            Policy(rules: [scopedEntry], groups: [RuleGroup(id: "list", isBlocklist: true)]),
            Policy(rules: [], localNetworkAddresses: ["not an address"])
        ]
        for policy in invalid {
            let validatorError = Result { try PolicyValidator.validate(policy) }.failureDescription
            let engineError = Result { try PolicyEngine(policy: policy) }.failureDescription
            XCTAssertNotNil(validatorError)
            XCTAssertEqual(validatorError, engineError)
        }
    }

    func testShapeErrorsAreReportedBeforeRankingErrors() {
        var badPriority = Rule(id: "first", action: .deny)
        badPriority.priority = Int(Int32.max) + 1
        let badHost = Rule(id: "second", action: .deny, destination: Destination(.host, "bad host"))
        XCTAssertThrowsError(try PolicyValidator.validate(Policy(rules: [badPriority, badHost]))) {
            XCTAssertEqual(String(describing: $0), "Invalid hostname for second")
        }
    }

    func testTheCompiledPolicyIndexesNamesAndSkipsDisabledEntries() throws {
        var entry = Rule(id: "e", action: .deny, destination: Destination(.domain, "Ads.Example"))
        entry.destination?.values = ["Ads.Example", "Tracker.Example"]
        entry.destination?.value = nil
        entry.groupID = "list"
        let group = RuleGroup(id: "list", isBlocklist: true, disabledDomains: ["tracker.example"])
        let compiled = try PolicyValidator.validate(Policy(rules: [entry], groups: [group]))
        XCTAssertEqual(compiled.aceValues["e"], ["ads.example", "tracker.example"])
        XCTAssertEqual(RuleMatcher(compiled: compiled).destinationNames(entry), ["ads.example"])
        XCTAssertEqual(compiled.positions["e"], 0)
    }

    func testTheEngineAndTheDNSMatcherBuiltFromOneCompiledPolicyAgree() throws {
        var allowCurl = Rule(id: "curl", action: .allow, priority: 1)
        allowCurl.process = IdentityPattern(path: Self.curl.path)
        var entry = Rule(id: "ads", action: .deny, destination: Destination(.domain, "ads.example"))
        entry.groupID = "list"
        let policy = Policy(rules: [allowCurl, entry], groups: [RuleGroup(id: "list", isBlocklist: true)])
        let compiled = try PolicyValidator.validate(policy)
        var engine = PolicyEngine(compiled: compiled)
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/usr/bin/other"), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9",
            remotePort: 443, verifiedHostnames: ["ads.example"], timestamp: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(engine.evaluate(flow).ruleID, "ads")
        let matcher = DNSBlockMatcher(compiled: compiled)
        XCTAssertEqual(matcher.decision(name: "ads.example", process: ProcessIdentity(path: "/usr/bin/other"), now: flow.timestamp)?.ruleID, "ads")
        XCTAssertNil(matcher.decision(name: "ads.example", process: Self.curl, now: flow.timestamp))
        XCTAssertEqual(DNSBlockMatcher(engine: engine).blockingNameCount, matcher.blockingNameCount)
    }
}

private extension Result {
    var failureDescription: String? {
        guard case .failure(let error) = self else { return nil }
        return String(describing: error)
    }
}
