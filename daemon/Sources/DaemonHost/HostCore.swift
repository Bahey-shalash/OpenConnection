import ConnectionHistory
import Foundation
import PolicyService
import ProcessIdentityBoundary
import TrafficStats

/// The collaborators every host has, whatever the settings switch on: the policy coordinator and the configuration service that feeds it, the
/// statistics, the change and DNS hubs, the process lifecycle tracker, the connection history and the two resolvers of who a process is.
struct HostCore: Sendable {
    let coordinator: PolicyCoordinator
    let configuration: ConfigurationService
    let traffic: TrafficStatsHub
    let changes: ServiceChangeHub
    /// DNS dashboard and log buffer (memory only), fed by the DNS proxy through the provider role.
    let dnsTelemetry: DNSTelemetryHub
    /// Process exec/exit events from the Endpoint Security extension (empty until that extension reports).
    let lifecycle: ProcessLifecycleTracker
    let history: ConnectionHistoryStore
    let identity: ProcessIdentityResolver
    let flowResolver: TrustedFlowResolver
}
