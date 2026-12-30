import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import PolicyService

/// F-02: the protection the filter keeps while the service is away follows what the service enforces (Block Everything first).
struct FilterProtectionTests {
    @Test("the interactive mode is ask, and Block Everything is closed, enforced through the configuration service")
    func protectionFollowsTheEnforcedSettings() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        #expect(await h.configuration.filterProtection() == .ask, "the interactive mode is the default")
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        #expect(await h.configuration.filterProtection() == .closed, "Block Everything is closed")
    }

    /// The owner's damaged-state answer: nil until the owner answers the launch question, then the answer, read from the enforced settings.
    @Test("the damaged-state answer is nil until the owner answers, then the answer")
    func damagedStateDefaultFollowsTheSetting() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        #expect(await h.configuration.enforcedSettings().filterDamagedStateDefault == nil, "not answered yet")
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"filterDamagedStateDefault":"block"}}}"#.utf8)))
        #expect(await h.configuration.enforcedSettings().filterDamagedStateDefault == .block)
    }

    /// A filter that starts before the service would otherwise block everything although nothing was to be checked.
    @Test("a protection that is switched off is open, whatever the mode, and Block Everything wins over it")
    func aProtectionThatIsSwitchedOffIsOpen() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        _ = try await h.configuration.apply(
            ConfigurationChange(expectedRevision: await h.configuration.revisions().revision, operations: [.setOperationMode(.silentDeny)]))
        #expect(await h.configuration.filterProtection() == .closed, "Block mode is closed")
        let steps = [
            (#""filterEnabled":false"#, FilterProtection.open), (#""filterEnabled":false,"blockAllTraffic":true"#, .closed),
            // Back on after a while: Block mode holds again.
            (#""filterEnabled":true"#, .closed)
        ]
        for (general, expected) in steps {
            let revision = await h.configuration.settings().revision
            _ = try await h.configuration.updateSettings(
                SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{\#(general)}}}"#.utf8)))
            #expect(await h.configuration.filterProtection() == expected, "\(general)")
        }
    }

    @Test("a changed switch or mode answers the filter's open call, so it asks for the protection at once")
    func aChangeWakesTheFilter() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .interactive))
        let owner = UUID()
        async let first = coordinator.flowsToEnd(owner: owner) { true }
        try await Task.sleep(for: .milliseconds(50))
        await coordinator.setControls(TrafficControls(blockAllTraffic: true))
        #expect(await first.isEmpty)
        async let second = coordinator.flowsToEnd(owner: owner) { true }
        try await Task.sleep(for: .milliseconds(50))
        try await coordinator.replacePolicy(Policy(rules: [], mode: .silentDeny))
        #expect(await second.isEmpty)
        for isOn in [false, true] {  // switched off for a while, and on again
            async let next = coordinator.flowsToEnd(owner: owner) { true }
            try await Task.sleep(for: .milliseconds(50))
            await coordinator.setControls(TrafficControls(filterEnabled: isOn))
            #expect(await next.isEmpty)
        }
    }
}
