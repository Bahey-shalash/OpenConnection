import Foundation

/// What a feature needs to build its service: the settings and the decisions made from them, the ports and the core of the host.
struct HostBuildContext: Sendable {
    let settings: DaemonSettings
    let features: HostFeatures
    let environment: HostEnvironment
    let core: HostCore
}

/// One optional part of the host. It says whether the settings turn it on, which storage it needs checked before anything is built, and
/// what it registers (its services and the parts the host reads).
protocol HostFeature: Sendable {
    func isEnabled(_ features: HostFeatures) -> Bool
    /// Refuses unsafe storage of this feature; called before anything of the host is built.
    func validateStorage(settings: DaemonSettings, boundary: LocalStorageBoundary) throws
    func register(into services: inout HostServices, context: HostBuildContext) async throws
}

extension HostFeature {
    func validateStorage(settings: DaemonSettings, boundary: LocalStorageBoundary) throws {}
}

/// Every optional feature of the host, in the order its service starts and stops. A new background service is one `HostFeature` type, one
/// line here and one decision in `HostFeatures`: preflight, wiring, `start` and shutdown follow from the list.
enum HostFeatureCatalog {
    static let all: [any HostFeature] = [NetworkDiscoveryFeature(), SubscriptionsFeature(), GeoFeature()]

    /// The features the decisions turn on.
    static func enabled(_ features: HostFeatures) -> [any HostFeature] { all.filter { $0.isEnabled(features) } }
}
