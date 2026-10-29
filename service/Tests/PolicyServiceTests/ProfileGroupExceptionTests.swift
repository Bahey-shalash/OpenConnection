import XCTest
import PolicyCore
@testable import PolicyService
import PolicyWire

/// A blocklist switched off for one profile (clone addition `RuleGroup.disabledInProfiles`).
final class ProfileGroupExceptionTests: XCTestCase {
    private func configuration() -> Configuration {
        var block = Rule(id: "telemetry-entry", action: .deny, destination: Destination(.domain, "telemetry.example"))
        block.groupID = "telemetry"
        let group = RuleGroup(id: "telemetry", isBlocklist: true, name: "Telemetry")
        var withException = group
        withException.disabledInProfiles = ["work"]
        return Configuration(
            policy: Policy(rules: [block], groups: [withException], mode: .silentAllow),
            profiles: [Profile(id: "work", name: "Work", mode: .silentAllow), Profile(id: "home", name: "Home", mode: .silentAllow)])
    }
    private func verdict(_ profile: String?) throws -> Action {
        var engine = try PolicyEngine(policy: ConfigurationProjection.effectivePolicy(configuration: configuration(), activeProfileID: profile))
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: "/Applications/Some.app/Contents/MacOS/Some"), userID: 501, direction: .outgoing, transport: .tcp,
            remoteAddress: "203.0.113.9", remotePort: 443, verifiedHostnames: ["api.telemetry.example"], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        return engine.evaluate(flow).action
    }
    func testTheBlocklistAppliesEverywhereExceptInTheProfileThatSwitchesItOff() throws {
        XCTAssertEqual(try verdict(nil), .deny, "no active profile")
        XCTAssertEqual(try verdict("home"), .deny)
        XCTAssertEqual(try verdict("work"), .allow, "the work profile lets it through")
    }
    func testTheSettingSurvivesEncoding() throws {
        var group = RuleGroup(id: "g", isBlocklist: true)
        group.disabledInProfiles = ["work"]
        let decoded = try JSONDecoder().decode(RuleGroup.self, from: JSONEncoder().encode(group))
        XCTAssertEqual(decoded.disabledInProfiles, ["work"])
    }
}
