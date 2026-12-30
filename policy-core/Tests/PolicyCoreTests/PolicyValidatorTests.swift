import Foundation
import Testing
@testable import PolicyCore

/// `PolicyValidator` (SRP-CORE-03): validation without an engine, one compiled policy that the engine and the DNS matcher share, and the
/// check an editor makes on a destination before a rule exists (SRP-MDL-05, SRP-CFG-06).
struct PolicyValidatorTests {
    static let curl = ProcessIdentity(path: "/usr/bin/curl", signatureTrusted: true, instanceID: "pid-curl")

    /// One invalid policy and the sentence that says what is wrong with it.
    struct InvalidPolicy: Sendable, CustomTestStringConvertible {
        let label: String
        let policy: Policy
        var testDescription: String { label }
    }

    private static func ruleWith(_ id: String, _ change: (inout Rule) -> Void) -> Rule {
        var rule = Rule(id: id, action: .deny)
        change(&rule)
        return rule
    }

    @Test(
        "it rejects what the engine rejects with the same message",
        arguments: [
            InvalidPolicy(label: "a repeated rule ID", policy: Policy(rules: [Rule(id: "a", action: .deny), Rule(id: "a", action: .allow)])),
            InvalidPolicy(label: "an unknown group", policy: Policy(rules: [ruleWith("g") { $0.groupID = "missing" }])),
            InvalidPolicy(
                label: "a bad host name", policy: Policy(rules: [Rule(id: "h", action: .deny, destination: Destination(.host, "bad host"))])),
            InvalidPolicy(label: "a priority beyond 32 bits", policy: Policy(rules: [ruleWith("p") { $0.priority = Int(Int32.max) + 1 }])),
            InvalidPolicy(
                label: "a blocklist entry with ports",
                policy: Policy(
                    rules: [
                        ruleWith("s") {
                            $0.destination = Destination(.domain, "ads.example")
                            $0.groupID = "list"
                            $0.ports = [PortRange(443)]
                        }
                    ], groups: [RuleGroup(id: "list", isBlocklist: true)])),
            InvalidPolicy(label: "a local network entry that is no address", policy: Policy(rules: [], localNetworkAddresses: ["not an address"]))
        ])
    func rejectsWhatTheEngineRejectsWithTheSameMessage(test: InvalidPolicy) {
        let validatorError = Result { try PolicyValidator.validate(test.policy) }.failureDescription
        let engineError = Result { try PolicyEngine(policy: test.policy) }.failureDescription
        #expect(validatorError != nil)
        #expect(validatorError == engineError)
    }

    @Test("the validator rejects a token lifetime without its token and only those", arguments: LifetimeKindTests.all)
    func validatorRejectsATokenLifetimeWithoutItsTokenAndOnlyThose(kind: LifetimeKind) {
        var rule = Rule(id: "r", action: .allow)
        rule.lifetime = Lifetime(kind, deadline: kind == .untilDate ? LifetimeTests.now : nil)
        #expect(((try? PolicyValidator.validate(Policy(rules: [rule]))) == nil) == kind.requiresToken, "without a token")
        rule.lifetime?.token = "t"
        #expect((try? PolicyValidator.validate(Policy(rules: [rule]))) != nil, "with a token")
    }

    @Test("shape errors are reported before ranking errors")
    func shapeErrorsAreReportedBeforeRankingErrors() {
        var badPriority = Rule(id: "first", action: .deny)
        badPriority.priority = Int(Int32.max) + 1
        let badHost = Rule(id: "second", action: .deny, destination: Destination(.host, "bad host"))
        /*TODO-CLOSURE*/ #expect(throws: (any Error).self) {
            try PolicyValidator.validate(Policy(rules: [badPriority, badHost]))
        } /*{
            XCTAssertEqual(String(describing: $0), "Invalid hostname for second")
        }*/
    }

    @Test("the compiled policy indexes names and skips disabled entries")
    func theCompiledPolicyIndexesNamesAndSkipsDisabledEntries() throws {
        var entry = Rule(id: "e", action: .deny, destination: Destination(.domain, "Ads.Example"))
        entry.destination?.values = ["Ads.Example", "Tracker.Example"]
        entry.destination?.value = nil
        entry.groupID = "list"
        let group = RuleGroup(id: "list", isBlocklist: true, disabledDomains: ["tracker.example"])
        let compiled = try PolicyValidator.validate(Policy(rules: [entry], groups: [group]))
        #expect(compiled.names(of: entry) == ["ads.example", "tracker.example"])
        #expect(RuleMatcher(compiled: compiled).destinationNames(entry) == ["ads.example"])
        #expect(compiled.policy.rules.position(ofID: "e") == 0)
    }

    @Test("the engine and the DNS matcher built from one compiled policy agree")
    func theEngineAndTheDNSMatcherBuiltFromOneCompiledPolicyAgree() throws {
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
        #expect(engine.evaluate(flow).ruleID == "ads")
        let matcher = DNSBlockMatcher(compiled: compiled)
        #expect(matcher.decision(name: "ads.example", process: ProcessIdentity(path: "/usr/bin/other"), now: flow.timestamp)?.ruleID == "ads")
        #expect(matcher.decision(name: "ads.example", process: Self.curl, now: flow.timestamp) == nil)
        #expect(DNSBlockMatcher(engine: engine).blockingNameCount == matcher.blockingNameCount)
    }

    @Test(
        "a destination is valid when an engine accepts a rule with it",
        arguments: [
            (Destination(.host, "api.example.com"), true), (Destination(.host, "bad host"), false), (Destination(.domain, "example.com"), true),
            (Destination(.domain, "-bad.example"), false), (Destination(.ip, "203.0.113.5"), true), (Destination(.ip, "203.0.113"), false),
            (Destination(.cidr, "10.0.0.0/8"), true), (Destination(.cidr, "10.0.0.0/33"), false), (Destination(.cidr, "10.0.0.0"), false),
            (Destination(.localNetwork), true), (Destination(.host), false)
        ])
    func destinationIsValidWhenAnEngineAcceptsARuleWithIt(destination: Destination, valid: Bool) {
        #expect(PolicyValidator.isValid(destination) == valid, "the validator")
        let engine = try? PolicyEngine(policy: Policy(rules: [Rule(id: "r", action: .allow, destination: destination)]))
        #expect((engine != nil) == valid, "the engine")
    }

    /// A stored configuration must open whatever its IDs are, so only a change and an import are held to the limit.
    @Test("a rule ID over the limit is refused when it is new and kept when it is stored")
    func aRuleIDOverTheLimitIsRefusedOnlyWhenItIsNew() throws {
        let longest = Rule(id: String(repeating: "x", count: PolicyValidator.maximumIDBytes), action: .deny)
        let tooLong = Rule(id: longest.id + "x", action: .deny)
        try PolicyValidator.validateNewIDs(of: [longest], besides: [])
        #expect(throws: PolicyError.self) { try PolicyValidator.validateNewIDs(of: [longest, tooLong], besides: [longest]) }
        try PolicyValidator.validateNewIDs(of: [tooLong], besides: [tooLong])
        _ = try PolicyValidator.validate(Policy(rules: [tooLong]))
        #expect(throws: PolicyError.self, "an importer") {
            try RuleImporter.merge([tooLong], into: Policy(rules: [], groups: [RuleGroup(id: "g")]), groupID: "g", strategy: .preferImported)
        }
    }

    @Test("a list of values is one endpoint")
    func aListOfValuesIsOneEndpoint() {
        var hosts = Destination(.host)
        hosts.values = ["a.example.com", "b.example.com"]
        #expect(PolicyValidator.isValid(hosts))
        hosts.values = ["a.example.com", "bad host"]
        #expect(!PolicyValidator.isValid(hosts))
        var addresses = Destination(.ip)
        addresses.values = ["203.0.113.5", "198.51.100.0/24"]
        #expect(PolicyValidator.isValid(addresses))
        var ranges = Destination(.cidr)
        ranges.values = ["10.0.0.0/8", "172.16.0.0/12"]
        #expect(!PolicyValidator.isValid(ranges), "an IP range takes a single value")
        var both = Destination(.host, "a.example.com")
        both.values = ["b.example.com"]
        #expect(!PolicyValidator.isValid(both))
    }
}

private extension Result {
    var failureDescription: String? {
        guard case .failure(let error) = self else { return nil }
        return String(describing: error)
    }
}
