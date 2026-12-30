import Foundation
import PolicyCore
import PolicyWire

/// Configures an XPC listener with mandatory per-message code identity checks before activation.
/// Passing an anonymous listener permits local transport tests without launchd or system changes.
public final class AuthenticatedAgentListener: NSObject, NSXPCListenerDelegate, Sendable {
    private let reference: XPCListenerReference
    public var listener: NSXPCListener { reference.listener }
    private let connections: PinnedConnections<ListenerOperationGate>
    private let coordinator: PolicyCoordinator
    private let configuration: ConfigurationService?
    private let traffic: TrafficStatsHub?
    private let writers: ConfigurationWriters
    private let subscriptions: (any SubscriptionManaging)?
    private let changes: ServiceChangeHub?
    private let dns: DNSTelemetryHub?
    private let classifier: any ClientOriginClassifying
    private let accessLog: ProgramAccessLog?
    private let removal: DataRemovalOrder?
    /// - Parameter writers: who may change the configuration and settings, store a rule for everyone with a reply, or see other
    ///   users' rows (owner decision 2): the users the daemon settings list, or the members of the `admin` group when they list none.
    ///   Everyone else whose connection passed the code pin may read and answer and cancel their own prompts. Decided once per
    ///   connection, when it is accepted.
    /// - Parameter subscriptions: the host's subscription manager; without one the subscription calls answer `unavailable`.
    /// - Parameter changes: the hub that feeds `AgentChangeReceiver`; without one `subscribeToChanges` answers `unavailable`.
    /// - Parameter originClassifier: decides once per connection whether the client runs under a terminal or a scripting host.
    /// - Parameter accessLog: where the calls of programs other than the app are written down.
    /// - Parameter removal: takes the word that the data goes with the service; without one that call answers `unavailable`.
    public init(
        listener: NSXPCListener, pin: PeerCodePin, coordinator: PolicyCoordinator, configuration: ConfigurationService? = nil, traffic: TrafficStatsHub? = nil,
        writers: ConfigurationWriters,
        subscriptions: (any SubscriptionManaging)? = nil, changes: ServiceChangeHub? = nil,
        originClassifier: any ClientOriginClassifying = ProcessAncestryClassifier(),
        dnsTelemetry: DNSTelemetryHub? = nil, accessLog: ProgramAccessLog? = nil, removal: DataRemovalOrder? = nil
    ) {
        self.dns = dnsTelemetry
        self.reference = XPCListenerReference(listener: listener)
        self.connections = PinnedConnections(role: .agent, pin: pin)
        self.coordinator = coordinator
        self.configuration = configuration
        self.traffic = traffic
        self.writers = writers
        self.subscriptions = subscriptions
        self.changes = changes
        self.classifier = originClassifier
        self.accessLog = accessLog
        self.removal = removal
        super.init()
        listener.delegate = self
    }
    public func activate() { connections.activate(listener) }
    /// Initiates shutdown. Use the awaited `stop()` to drain the calls in progress.
    public func invalidate() {
        for gate in connections.beginShutdown(listener) { Task { await gate.closeAndWait() } }
    }
    public func stop() async {
        for gate in connections.beginShutdown(listener) { await gate.closeAndWait() }
    }
    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let binding = ConnectionBinding(connection)
        let origin = classifier.origin(ofProcess: connection.processIdentifier)
        let actor = ConfigurationActor(userID: binding.userID, isAdministrator: writers.includes(binding.userID), origin: origin)
        let pushes = AgentPushSubscriptions(connection: connection, changes: changes, dns: dns)
        let endpoint = AgentEndpoint(
            binding: binding, authority: AgentAuthority(principal: binding.principal, actor: actor, configuration: configuration, accessLog: accessLog),
            coordinator: coordinator,
            traffic: traffic, subscriptions: subscriptions, pushes: pushes, removal: removal)
        let gate = endpoint.operations
        return connections.accept(
            connection, exported: endpoint, entry: gate, narrower: origin == .direct ? classifier.directPin : nil, invalidated: { pushes.unsubscribeAll() },
            ended: { await gate.closeAndWait() })
    }
}
