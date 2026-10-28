import Foundation
import XCTest
@testable import DaemonHost

/// Pins the validation of the Mach service names and pinned roles in the daemon settings (invariants.md D57): namespace, length,
/// character set, the two forbidden shapes, and that the three roles never share a name.
final class MachServiceLabelTests: XCTestCase {
    private func settings(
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

    private func assertRefused(_ settings: DaemonSettings, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try settings.validate(), message, file: file, line: line)
    }

    /// Pins invariants.md D57: the three shipped names pass, with and without the lifecycle role.
    func testShippedNamesValidate() {
        XCTAssertNoThrow(try settings().validate())
        XCTAssertNoThrow(try settings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.endpointsecurity")).validate())
    }

    /// Pins invariants.md D57: at most 128 bytes, the namespace prefix `local.openconnection.`, and only letters, digits, `-` and `.`.
    func testLengthPrefixAndCharacterSet() throws {
        let prefix = "local.openconnection."
        XCTAssertEqual(prefix.utf8.count, 21)
        let exactly128 = prefix + String(repeating: "a", count: 107)
        XCTAssertEqual(exactly128.utf8.count, 128)
        XCTAssertNoThrow(try settings(provider: exactly128).validate())
        assertRefused(settings(provider: exactly128 + "a"), "129 bytes")
        assertRefused(settings(provider: "local.openconnectionx.policy"), "prefix without the dot")
        assertRefused(settings(provider: "local.openconnection"), "prefix alone")
        let invalid = [
            "local.openconnection.a_b",
            "local.openconnection.a b",
            "local.openconnection.a/b",
            "local.openconnection.a\u{e9}",
            "local.openconnection.a:b"
        ]
        for name in invalid {
            assertRefused(settings(provider: name), name)
        }
        XCTAssertNoThrow(try settings(provider: "local.openconnection.A-z.0-9", agent: "local.openconnection.agent").validate())
    }

    /// Pins invariants.md D57: a name never contains `..` and never ends in a dot.
    func testDoubleDotAndTrailingDotAreRefused() {
        assertRefused(settings(provider: "local.openconnection..policy"), "double dot")
        assertRefused(settings(provider: "local.openconnection.policy."), "trailing dot")
        assertRefused(settings(agent: "local.openconnection.a..b"), "double dot in the agent name")
    }

    /// Pins invariants.md D57: the provider and agent services differ, and the lifecycle service differs from both.
    func testTheThreeRolesNeverShareAName() {
        assertRefused(settings(agent: "local.openconnection.policy.provider"), "provider and agent share a name")
        assertRefused(
            settings(lifecycle: ("local.openconnection.policy.provider", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle shares the provider name")
        assertRefused(
            settings(lifecycle: ("local.openconnection.policy.agent", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle shares the agent name")
    }

    /// Pins invariants.md D57: the lifecycle role is set all together, with its own bundle identifier and a valid team, or not at all.
    func testLifecycleRoleIsAllOrNothingAndNeedsItsOwnPins() {
        let partial = DaemonSettings(
            providerTeam: "A1B2C3D4E5", providerBundleIdentifier: "local.openconnection.filter", agentTeam: "A1B2C3D4E5",
            agentBundleIdentifier: "local.openconnection.app", providerMachService: "local.openconnection.policy.provider",
            agentMachService: "local.openconnection.policy.agent", configurationPath: "/private/tmp/oc-mach-labels/configuration.enc",
            historyPath: "/private/tmp/oc-mach-labels/history.enc", keychainAccount: "master-v1", keyIdentifier: "configuration-v1",
            lifecycleMachService: "local.openconnection.policy.lifecycle")
        assertRefused(partial, "only the service is set")
        assertRefused(
            settings(lifecycle: ("local.openconnection.policy.lifecycle", "a1b2c3d4e5", "local.openconnection.endpointsecurity")),
            "lower-case team")
        assertRefused(
            settings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.filter")),
            "lifecycle bundle identifier is the filter's")
        assertRefused(
            settings(lifecycle: ("local.openconnection.policy.lifecycle", "A1B2C3D4E5", "local.openconnection.app")),
            "lifecycle bundle identifier is the app's")
        assertRefused(
            settings(lifecycle: ("other.service", "A1B2C3D4E5", "local.openconnection.endpointsecurity")),
            "lifecycle service outside the namespace")
    }
}
