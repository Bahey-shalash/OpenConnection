import Clocks
import Foundation
import PolicyService
import ProcessIdentityBoundary
import TrafficStats

/// The collaborators every host has, whatever the settings switch on: the policy coordinator and the configuration service that feeds it, the
/// statistics, which also hold the connection history, the change and DNS hubs, the process lifecycle tracker and the two resolvers of who a
/// process is.
struct HostCore: Sendable {
    let coordinator: PolicyCoordinator
    let configuration: ConfigurationService
    /// What programs other than the app did or tried.
    let accessLog: ProgramAccessLog
    let traffic: TrafficStatsHub
    let changes: ServiceChangeHub
    /// DNS dashboard and log buffer (memory only), fed by the DNS proxy through the provider role.
    let dnsTelemetry: DNSTelemetryHub
    /// Process exec/exit events from the Endpoint Security extension (empty until that extension reports).
    let lifecycle: ProcessLifecycleTracker
    let identity: any ProcessIdentityResolving
    let flowResolver: TrustedFlowResolver
    /// Whether the owner wants the data gone with the service.
    let removal: DataRemovalOrder
    /// Ends the rest of the service's tick: woken by a question, a connection to record or anything else that has to be written.
    let alarm: WakeableSleep
}
