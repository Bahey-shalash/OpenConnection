import XCTest
import PolicyCore
@testable import OpenConnectionKit

final class RuleDraftTests: XCTestCase {
    func testEveryFieldRoundTripsThroughDraft() throws {
        var rule = Rule(id: "r1", action: .deny, priority: 2, destination: Destination(.cidr, "10.0.0.0/8"))
        rule.enabled = false
        rule.groupID = nil
        rule.profileID = nil
        rule.process = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        rule.helper = IdentityPattern(path: "/bin/zsh")
        rule.userID = 502
        rule.direction = .incoming
        rule.transport = .udp
        rule.protocolNumber = 17
        rule.notes = "hello"
        rule.ports = [PortRange(53), PortRange(8000, 8100)]
        rule.lifetime = Lifetime(.untilProcessExit, token: "tok")
        rule.hideFromMonitor = true
        rule.notify = true
        rule.playSound = true
        rule.requiresLocalIdentityBaseline = true
        let back = try RuleDraft(rule: rule, now: Date(timeIntervalSince1970: 1_800_000_000)).makeRule()
        XCTAssertEqual(back.id, "r1")
        XCTAssertEqual(back.action, .deny)
        XCTAssertEqual(back.enabled, false)
        XCTAssertEqual(back.priority, 2)
        XCTAssertEqual(back.process, rule.process)
        XCTAssertEqual(back.helper, rule.helper)
        XCTAssertEqual(back.userID, 502)
        XCTAssertEqual(back.direction, .incoming)
        XCTAssertEqual(back.transport, .udp)
        XCTAssertEqual(back.protocolNumber, 17)
        XCTAssertEqual(back.notes, "hello")
        XCTAssertEqual(RuleDraft.formatPorts(back.ports), "53, 8000-8100")
        XCTAssertEqual(back.destination?.kind, .cidr)
        XCTAssertEqual(back.destination?.value, "10.0.0.0/8")
        XCTAssertEqual(back.lifetime?.kind, .untilProcessExit)
        XCTAssertEqual(back.lifetime?.token, "tok")
        XCTAssertEqual(back.hideFromMonitor, true)
        XCTAssertEqual(back.notify, true)
        XCTAssertEqual(back.playSound, true)
        XCTAssertEqual(back.requiresLocalIdentityBaseline, true)
    }
    func testPortParsing() throws {
        XCTAssertEqual(try RuleDraft.parsePorts("80, 443 8000-8100").count, 3)
        XCTAssertThrowsError(try RuleDraft.parsePorts("70000"))
        XCTAssertThrowsError(try RuleDraft.parsePorts("90-80"))
        XCTAssertThrowsError(try RuleDraft.parsePorts("http"))
        XCTAssertTrue(try RuleDraft.parsePorts("").isEmpty)
    }
    func testValidationBlocksBadInput() {
        var d = RuleDraft(now: Date(timeIntervalSince1970: 1_800_000_000))
        d.destinationKind = .domain
        d.destinationText = "not a domain!"
        XCTAssertTrue(d.hasErrors)
        d.destinationText = "example.com"
        XCTAssertFalse(d.hasErrors)
        d.process.mode = .path
        d.process.path = "relative/path"
        XCTAssertTrue(d.hasErrors)
        d.process.path = "/bin/ls"
        XCTAssertFalse(d.hasErrors)
        d.ports = "99999"
        XCTAssertTrue(d.hasErrors)
        d.ports = ""
        d.lifetimeKind = .untilLogout
        XCTAssertTrue(d.hasErrors)
        d.lifetimeToken = "session"
        XCTAssertFalse(d.hasErrors)
        d.lifetimeToken = ""
        d.lifetimeKind = .untilLogin
        XCTAssertTrue(d.hasErrors, "an untilLogin rule needs a login-session token like the other token lifetimes")
        d.lifetimeToken = "session"
        XCTAssertFalse(d.hasErrors)
        XCTAssertEqual(try d.makeRule().lifetime?.kind, .untilLogin)
        d.lifetimeKind = .forever
        d.transport = .other
        XCTAssertTrue(d.hasErrors)
        d.transport = nil
        d.customProtocolNumber = "300"
        XCTAssertTrue(d.hasErrors)
        d.customProtocolNumber = "47"
        XCTAssertFalse(d.hasErrors)
        d.destinationKind = .ip
        d.destinationText = "999.1.1.1"
        XCTAssertTrue(d.hasErrors)
    }
    func testListDestinationKeepsOneLogicalEndpointAndWarns() throws {
        var d = RuleDraft(now: Date(timeIntervalSince1970: 1_800_000_000))
        d.destinationKind = .host
        d.destinationText = "a.example.com, b.example.com"
        let rule = try d.makeRule()
        XCTAssertEqual(rule.destination?.values, ["a.example.com", "b.example.com"])
        XCTAssertNil(rule.destination?.value, "the engine requires value to be empty when a list is given")
        XCTAssertFalse(d.hasErrors)
        XCTAssertTrue(d.validate(now: Date(timeIntervalSince1970: 1_800_000_000)).isEmpty, "the engine now evaluates every list entry, so there is no warning")
        _ = try PolicyEngine(policy: Policy(rules: [rule]))
        d.destinationKind = .ip
        d.destinationText = "192.0.2.1, 192.0.2.2"
        XCTAssertNoThrow(try PolicyEngine(policy: Policy(rules: [try d.makeRule()])))
        d.destinationKind = .cidr
        d.destinationText = "10.0.0.0/8, 172.16.0.0/12"
        XCTAssertTrue(d.hasErrors, "a CIDR takes a single value")
        d.destinationText = "10.0.0.0/8"
        XCTAssertFalse(d.hasErrors)
        XCTAssertEqual(try d.makeRule().destination?.value, "10.0.0.0/8")
    }
    func testMakeRuleThrowsWithFirstError() {
        var d = RuleDraft(now: Date(timeIntervalSince1970: 1_800_000_000))
        d.process.mode = .codeID
        XCTAssertThrowsError(try d.makeRule())
    }
    func testSummaryText() {
        var r = domainRule(.deny, "example.com")
        r.ports = [PortRange(443)]
        r.transport = .tcp
        r.direction = .outgoing
        XCTAssertEqual(RuleSummary.describe(r), "deny outgoing TCP connections to domain example.com on port 443")
        XCTAssertEqual(RuleSummary.processName(nil), "Any Process")
        XCTAssertEqual(RuleSummary.processName(IdentityPattern(path: "/usr/bin/ssh")), "ssh")
    }

    /// A date rule is live until its deadline is earlier than now (`Lifetime.hasExpired(at:)`), so the editor warns only after it.
    func testTheExpiryWarningFollowsTheEnginesDeadlineRule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = RuleDraft(now: now)
        draft.lifetimeKind = .untilDate
        draft.deadline = now
        XCTAssertFalse(draft.validate(now: now).contains { $0.field == "Lifetime" })
        XCTAssertTrue(draft.validate(now: now.addingTimeInterval(1)).contains { $0.field == "Lifetime" && $0.severity == .warning })
    }

    /// Every lifetime PolicyCore says carries a token asks for one, and no other does.
    func testTheEditorAsksForATokenExactlyWhenPolicyCoreSaysTheLifetimeNeedsOne() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for kind in [LifetimeKind.forever, .once, .untilDate, .untilProcessExit, .untilLogout, .untilRestart, .untilLogin] {
            var draft = RuleDraft(now: now)
            draft.lifetimeKind = kind
            draft.deadline = now.addingTimeInterval(60)
            XCTAssertEqual(draft.validate(now: now).contains { $0.field == "Lifetime" && $0.severity == .error }, kind.requiresToken, "\(kind)")
        }
    }
}
