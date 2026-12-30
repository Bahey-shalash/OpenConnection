import Foundation

/// Every name the processes use to find and pin each other (CC-ARCH-03): Mach services, the launchd job and the bundle
/// identifiers. The agent connection is authenticated by these names together with the code-signing requirements, so a copy
/// elsewhere in Swift is a bug. The same values are in `deployment/identities.json`, which the project generator, the
/// installer scripts and `verify.py` read; check.py compares the two.
public enum ServiceNames {
    /// The prefix every OpenConnection name starts with.
    public static let namespace = "local.openconnection."

    /// The daemon's listener for the app and the command line tool (`AgentRPC`).
    public static let agentMachService = "local.openconnection.policy.agent"
    /// The daemon's listener for the filter and DNS proxy providers (`ProviderRPC`).
    public static let providerMachService = "local.openconnection.policy.provider"
    /// The daemon's listener for the Endpoint Security extension (`LifecycleRPC`).
    public static let lifecycleMachService = "local.openconnection.policy.lifecycle"

    /// The launchd job of the daemon and the name of its plist in the app bundle (`SMAppService.daemon(plistName:)`).
    public static let launchdLabel = "local.openconnection.policy"
    public static let launchdPlistName = "local.openconnection.policy.plist"

    public static let appBundleIdentifier = "local.openconnection.app"
    public static let filterBundleIdentifier = "local.openconnection.filter"
    public static let endpointSecurityBundleIdentifier = "local.openconnection.endpointsecurity"
    public static let daemonBundleIdentifier = "local.openconnection.daemon"
    public static let commandLineBundleIdentifier = "local.openconnection.cli"

    /// The folder of the service, which holds everything it keeps on disk (`paths.dataDirectory` of deployment/identities.json).
    public static let dataFolder = "/Library/Application Support/OpenConnection"

    /// Unified-log subsystem of the service, the daemon and the extensions (`ServiceLog`).
    public static let logSubsystem = "local.openconnection"
}
