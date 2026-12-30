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
}
