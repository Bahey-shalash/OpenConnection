import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// A blocklist switched off for one profile (clone addition `RuleGroup.disabledInProfiles`), through the effective policy.
struct ConfigurationProjectionTests {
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

    @Test("a blocklist applies everywhere except in the profile that switches it off")
    func theBlocklistAppliesEverywhereExceptInTheProfileThatSwitchesItOff() throws {
        #expect(try verdict(nil) == .deny, "no active profile")
        #expect(try verdict("home") == .deny)
        #expect(try verdict("work") == .allow, "the work profile lets it through")
    }
}

extension ConfigurationServiceTests {
    /// The filter is switched off in the settings, where the app shows it. An old backup could leave a second switch in the rules.
    @Test("rules that say the filter is off do not switch it off, neither saved ones nor a replacement")
    func theRulesDoNotSwitchTheFilterOff() async throws {
        func action(_ id: String, _ coordinator: PolicyCoordinator) async throws -> Action? {
            guard case .decided(let decision) = try await coordinator.evaluate(flow(id), principal: principal) else { return nil }
            return decision.action
        }
        var off = Configuration(policy: Policy(rules: [Rule(id: "block", action: .deny)], mode: .silentAllow, filterEnabled: false))
        let f = try await fixture(off)
        #expect(try await action("saved", f.coordinator) == .deny)
        #expect(await f.service.currentPolicy().filterEnabled == nil)
        off.policy.rules.append(Rule(id: "second", action: .deny))
        _ = try await f.service.apply(ConfigurationChange(expectedRevision: 1, operations: [.replaceConfiguration(off)]), as: administrator())
        #expect(try await action("replaced", f.coordinator) == .deny)
        #expect(try await f.store.load()?.configuration.policy.filterEnabled == nil)
    }
}
