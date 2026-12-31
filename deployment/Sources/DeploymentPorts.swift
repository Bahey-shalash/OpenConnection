import Foundation

// The platform calls `DeploymentController` makes, as ports this layer owns (DIP-DEP-02). `DeploymentPlatform.swift` holds the adapters that call
// SystemExtensions, NetworkExtension, ServiceManagement and the main bundle; the controller and its tests see only these types. Every port is
// main-actor: the controller is, and an adapter hands on every answer of the system on the main queue.

/// One request to the system-extension service. The controller makes the value and records it before it submits it, so a service that answers
/// at once still finds the request recorded; the service names the same value in each answer.
struct SystemExtensionRequest: Hashable, Sendable {
    enum Kind: Sendable { case activation, deactivation }

    let id = UUID()
    let kind: Kind
    /// The bundle identifier of the system extension the request is about.
    let identifier: String
}

/// How a request that was not refused ended.
enum SystemExtensionOutcome: Equatable, Sendable {
    case completed
    /// macOS finishes the request only after a restart.
    case needsRestart
}

/// Whether one extension may replace another that is already installed.
enum ReplacementDecision: Equatable, Sendable { case replace, cancel }

/// What the system reports about one installed version of an extension.
struct ExtensionState: Sendable, Equatable {
    let isEnabled: Bool, isUninstalling: Bool, isAwaitingUserApproval: Bool
    /// Its `CFBundleVersion`.
    var version = ""
}

/// What a service reports back about the requests it was given, on the main actor. The controller records a request before it submits it, so an
/// answer that comes while `submit` is still running finds it.
@MainActor protocol SystemExtensionServiceDelegate: AnyObject {
    /// macOS needs the user's approval in System Settings before the request can go on.
    func systemExtensionNeedsUserApproval(_ request: SystemExtensionRequest)
    /// The request ended without a result; `message` is the system's own description.
    func systemExtension(_ request: SystemExtensionRequest, didFailWithMessage message: String)
    func systemExtension(_ request: SystemExtensionRequest, didFinishWith outcome: SystemExtensionOutcome)
    /// An extension with the identifier `existing` is installed and `replacement` would take its place. The answer is the system's too: anything
    /// but `.replace` leaves the installed one.
    func systemExtension(_ request: SystemExtensionRequest, replacing existing: String, with replacement: String) -> ReplacementDecision
}

/// Submits activation and deactivation requests for system extensions and looks up what is installed.
@MainActor protocol SystemExtensionService: AnyObject {
    var delegate: (any SystemExtensionServiceDelegate)? { get set }
    /// Starts `request`; the delegate hears how it goes.
    func submit(_ request: SystemExtensionRequest)
    /// Every installed version of the extension (an old one can wait for a restart next to the new one), or nil when the lookup failed.
    func installedStates(ofExtension identifier: String) async -> [ExtensionState]?
    /// The `CFBundleVersion` of the extension inside this app, or nil when the app carries none.
    func bundledVersion(ofExtension identifier: String) -> String?
}

/// A saved Network Extension configuration: the preference one provider keeps in the system.
@MainActor protocol ProviderConfigurationStore: AnyObject {
    /// Reads the saved configuration from the system.
    func load() async throws
    /// Whether a provider configuration is saved (as of the last `load`).
    var isConfigured: Bool { get }
    /// Whether the saved configuration is switched on (as of the last `load`).
    var isEnabled: Bool { get }
    /// Removes the saved configuration from the system.
    func remove() async throws
}

/// What the content filter's saved configuration says. The adapter writes the system's own types from it.
struct FilterConfiguration: Equatable, Sendable {
    let description: String
    let organization: String
    let filterSockets: Bool
    let filterPackets: Bool
    /// The bundle identifier of the system extension that provides the filter.
    let providerBundleIdentifier: String
}

/// The content filter's configuration (`NEFilterManager`). It is always saved as a firewall.
@MainActor protocol FilterConfigurationStore: ProviderConfigurationStore {
    /// Sets `configuration` on the loaded manager, switches it on and saves it.
    func saveEnabled(_ configuration: FilterConfiguration) async throws
    /// Switches the loaded manager off and saves it, leaving the rest of the configuration as it is.
    func saveDisabled() async throws
}

/// What the DNS proxy's saved configuration says.
struct DNSProxyConfiguration {
    let description: String
    /// The bundle identifier of the system extension that provides the proxy.
    let providerBundleIdentifier: String
    /// What the system hands the provider (`DNSProxySettings.providerConfiguration()`).
    let providerConfiguration: [String: Any]
}

/// The DNS proxy's configuration (`NEDNSProxyManager`).
@MainActor protocol DNSProxyConfigurationStore: ProviderConfigurationStore {
    /// Sets `configuration` on the loaded manager, switches it on and saves it.
    func saveEnabled(_ configuration: DNSProxyConfiguration) async throws
    /// Switches the loaded manager off and saves it, leaving the rest of the configuration as it is.
    func saveDisabled() async throws
}

/// The registration of the policy daemon with the system (`SMAppService`).
@MainActor protocol DaemonRegistration: AnyObject {
    func register() throws
    /// What the system reports about the registration now, or nil when it reports the daemon as not registered or not found.
    var step: DeploymentStep? { get }
    /// Whether the job was registered from another description than the one in this app. macOS reads the description when the daemon is
    /// registered and never again, so an update of the app does not bring a new one into force.
    var isOutdated: Bool { get }
    /// Keeps this app's description as the one the job was registered from. For a registration that macOS has just taken.
    func rememberRegisteredJob()
    /// Set while the job is taken out of macOS's list to be put in again, and kept over launches: an app that ends in between finishes it.
    var isBeingRenewed: Bool { get set }
    func unregister() async throws
}

/// The registration of the app itself as something macOS opens at login (`SMAppService.mainApp`).
@MainActor protocol LoginItemRegistration: AnyObject {
    /// What the system reports now: completed when macOS opens the app at login, awaiting approval when the person switched it off in System
    /// Settings, nil when it is not registered.
    var step: DeploymentStep? { get }
    func register() throws
    func unregister() async throws
}

/// What the build wrote about its signing.
@MainActor protocol SigningMetadata {
    /// The signing team of this build (`OpenConnectionSigningTeam` in the app's Info.plist), or nil when the build has none.
    var team: String? { get }
}
