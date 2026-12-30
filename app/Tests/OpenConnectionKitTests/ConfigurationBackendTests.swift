import PolicyWire
import Testing
@testable import OpenConnectionKit

/// What a configuration backend offers when it has only the calls every service has.
struct ConfigurationBackendTests {
    /// A backend that offers only what every service has.
    private struct NoCallsBackend: ConfigurationBackend {
        func revisions() async throws -> ConfigurationRevisions { throw StoreError.invalid("none") }
        func snapshot(with lists: BlocklistChoice) async throws -> ConfigurationSnapshot { throw StoreError.invalid("none") }
        func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { throw StoreError.invalid("none") }
        func settingsSnapshot() async throws -> SettingsSnapshot { throw StoreError.invalid("none") }
        func pushSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { throw StoreError.invalid("none") }
        func ruleUsage() async throws -> [RuleUsageEntry] { [] }
    }

    @Test("a backend without the erase call refuses")
    func backendWithoutTheEraseCallRefuses() async {
        await #expect(throws: StoreError.self, "a backend without the call erased") {
            _ = try await NoCallsBackend().eraseHistory(includeRuleUsage: false)
        }
    }
}
