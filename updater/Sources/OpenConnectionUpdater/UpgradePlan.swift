import Foundation

/// Ordered plan for upgrading the app together with its daemon and system extension.
/// This is a plan, not an implementation: activating a system extension or replacing a root daemon
/// needs a signed and notarised build with the right entitlements, which this project does not have.
/// The app drives the plan after `UpdateController.install` and keeps the steps idempotent.
public struct UpgradeStep: Equatable, Sendable {
    public enum Component: String, Sendable { case app, daemon, systemExtension, dnsProxy }
    public let order: Int
    public let component: Component
    public let action: String
    public let rollback: String
}

public enum UpgradePlan {
    public static let steps: [UpgradeStep] = [
        .init(
            order: 1, component: .app,
            action: "Stage, verify (feed signature, SHA-256, code signature, Team ID) and keep the old bundle. Do not touch anything running.",
            rollback: "Delete the staging directory."),
        .init(
            order: 2, component: .daemon,
            action: "Stop filtering decisions: ask the daemon to enter pass-through (fail-open or fail-closed per the user's setting) and flush state to disk.",
            rollback: "Ask the daemon to leave pass-through."),
        .init(
            order: 3, component: .app, action: "Atomically replace the app bundle (AtomicInstaller). The old bundle moves to the backup folder.",
            rollback: "Swap the previous bundle back."),
        .init(
            order: 4, component: .systemExtension,
            action:
                "Submit an OSSystemExtensionRequest for the new extension first. A newer CFBundleVersion replaces the old one after the user "
                + "approves; the extension keeps its rules in the daemon, so no state is lost.",
            rollback:
                "If activation fails or is not approved, the old extension stays active (the OS only replaces on success). Keep running with the "
                + "old extension and the old app bundle restored."
        ),
        .init(
            order: 5, component: .daemon,
            action:
                "Replace the daemon next: unload the launchd job, install the new binary and plist through the privileged helper (SMAppService), "
                + "load it, wait for the XPC handshake with the new protocol version.",
            rollback:
                "Reload the previous daemon binary kept next to the app backup; re-run step 4 against the old extension if its version was already replaced."),
        .init(
            order: 6, component: .dnsProxy,
            action: "Re-enable the DNS proxy and content filter providers (they restart with the extension) and verify with a health probe.",
            rollback: "Same as step 5 rollback."),
        .init(
            order: 7, component: .app,
            action:
                "Relaunch the app. On first launch of the new version run the schema migration; if the daemon reports an incompatible protocol, "
                + "show the rollback prompt (rollbackToPrevious).",
            rollback: "rollbackToPrevious, then repeat steps 4 to 6 in reverse versions.")
    ]
    /// Ordering rule: extension before daemon before app relaunch, so the daemon never talks to an extension newer than itself without a
    /// handshake. Protocols must stay compatible for one version in each direction.
    public static let compatibilityRule =
        "Each release must speak the previous release's daemon/extension protocol, because steps 4 and 5 are not atomic together."
}
