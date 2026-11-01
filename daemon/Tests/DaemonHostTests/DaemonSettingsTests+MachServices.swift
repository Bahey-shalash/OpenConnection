import Testing

@testable import DaemonHost

/// The validation of the Mach service names and pinned roles in the daemon settings (invariants.md D57): namespace, length, character
/// set, the two forbidden shapes, and that the three roles never share a name.
extension DaemonSettingsTests {
    private func machSettings(
        provider: String = "local.openconnection.policy.provider", agent: String = "local.openconnection.policy.agent",
        lifecycle: (service: String, team: String, bundle: String)? = nil
    ) -> DaemonSettings {
        DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.app", providerMachService: provider, agentMachService: agent,
            configurationPath: "/private/tmp/oc-mach-labels/configuration.enc", historyPath: "/private/tmp/oc-mach-labels/history.enc",
            keychainAccount: "master-v1", keyIdentifier: "configuration-v1", lifecycleMachService: lifecycle?.service,
            lifecycleTeam: lifecycle?.team, lifecycleBundleIdentifier: lifecycle?.bundle)
    }

    private func assertRefused(_ settings: DaemonSettings, _ message: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: (any Error).self, "\(message)", sourceLocation: sourceLocation) { try settings.validate() }
    }

    /// Pins invariants.md D57: the three shipped names pass, with and without the lifecycle role.
    @Test("the shipped Mach service names validate")
    func shippedMachServiceNamesValidate() {
        #expect(throws: Never.self) { try machSettings().validate() }
        #expect(throws: Never.self) {
            try machSettings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.endpointsecurity")).validate()
        }
    }

    /// Pins invariants.md D57: at most 128 bytes, the namespace prefix `local.openconnection.`, and only letters, digits, `-` and `.`.
    @Test("a name is at most 128 bytes, inside the namespace and made of letters, digits, dashes and dots")
    func nameIsAtMost128BytesInsideTheNamespaceAndMadeOfLettersDigitsDashesAndDots() {
        let prefix = "local.openconnection."
        #expect(prefix.utf8.count == 21)
        let exactly128 = prefix + String(repeating: "a", count: 107)
        #expect(exactly128.utf8.count == 128)
        #expect(throws: Never.self) { try machSettings(provider: exactly128).validate() }
        assertRefused(machSettings(provider: exactly128 + "a"), "129 bytes")
        assertRefused(machSettings(provider: "local.openconnectionx.policy"), "prefix without the dot")
        assertRefused(machSettings(provider: "local.openconnection"), "prefix alone")
        #expect(throws: Never.self) { try machSettings(provider: "local.openconnection.A-z.0-9", agent: "local.openconnection.agent").validate() }
    }

    @Test(
        "a name with a character outside letters, digits, dashes and dots is refused",
        arguments: [
            "local.openconnection.a_b", "local.openconnection.a b", "local.openconnection.a/b", "local.openconnection.a\u{e9}", "local.openconnection.a:b"
        ])
    func nameWithACharacterOutsideLettersDigitsDashesAndDotsIsRefused(name: String) {
        assertRefused(machSettings(provider: name), name)
    }

    /// Pins invariants.md D57: a name never contains `..` and never ends in a dot.
    @Test("a name with a double dot or a trailing dot is refused")
    func nameWithADoubleDotOrATrailingDotIsRefused() {
        assertRefused(machSettings(provider: "local.openconnection..policy"), "double dot")
        assertRefused(machSettings(provider: "local.openconnection.policy."), "trailing dot")
        assertRefused(machSettings(agent: "local.openconnection.a..b"), "double dot in the agent name")
    }

    /// Pins invariants.md D57: the provider and agent services differ, and the lifecycle service differs from both.
    @Test("the three roles never share a name")
    func threeRolesNeverShareAName() {
        assertRefused(machSettings(agent: "local.openconnection.policy.provider"), "provider and agent share a name")
        assertRefused(
            machSettings(lifecycle: ("local.openconnection.policy.provider", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle shares the provider name")
        assertRefused(
            machSettings(lifecycle: ("local.openconnection.policy.agent", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle shares the agent name")
    }

    /// Pins invariants.md D57: the lifecycle role is set all together, with its own bundle identifier and a valid team, or not at all.
    @Test("the lifecycle role is all or nothing and needs its own pins")
    func lifecycleRoleIsAllOrNothingAndNeedsItsOwnPins() {
        let partial = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.app", providerMachService: "local.openconnection.policy.provider",
            agentMachService: "local.openconnection.policy.agent", configurationPath: "/private/tmp/oc-mach-labels/configuration.enc",
            historyPath: "/private/tmp/oc-mach-labels/history.enc", keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            lifecycleMachService: "local.openconnection.policy.lifecycle")
        assertRefused(partial, "only the service is set")
        assertRefused(
            machSettings(lifecycle: ("local.openconnection.policy.lifecycle", "a1b2c3d4e5", "local.openconnection.endpointsecurity")),
            "lower-case team")
        assertRefused(
            machSettings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.filter")),
            "lifecycle bundle identifier is the filter's")
        assertRefused(
            machSettings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.app")),
            "lifecycle bundle identifier is the app's")
        assertRefused(
            machSettings(lifecycle: ("other.service", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle service outside the namespace")
    }
}
