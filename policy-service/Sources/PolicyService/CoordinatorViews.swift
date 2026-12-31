import Foundation
import PolicyCore
import PolicyWire

// The narrow views of `PolicyCoordinator` the provider role sees (ISP-SVC-02): a provider connection reaches the coordinator only
// through these, so a reader can tell which calls the filter and the DNS proxy make, and a test can stand in for either.

/// What a provider connection's flow session may ask: admit the flows it owns, poll and retire them, and the service's time.
protocol FlowAdmission: Sendable {
    /// The service's trusted time.
    var currentTime: Date { get }
    /// Application change protection, nil when it is off.
    var identityGuard: ApplicationIdentityGuard? { get }
    /// The switches in force, which can differ from the saved ones when a pause ended that could not be saved.
    func currentControls() async -> TrafficControls
    func evaluateProvider(
        _ flow: Flow, principal: AgentPrincipal, owner: UUID, identityChange: IdentityChange?, running: RunningFlow?
    ) async throws -> Evaluation
    func providerDecision(for flowID: String, owner: UUID) async throws -> ServiceDecision?
    /// The same as soon as there is one; nil when the flow is retired or `forgetCalls` or a later call for it ends this one.
    func nextProviderDecision(for flowID: String, owner: UUID, isOpen: @Sendable () -> Bool) async throws -> ServiceDecision?
    @discardableResult func retireProvider(flowID: String, owner: UUID) async -> Bool
    /// The allowed connections of `owner` that must end; returns once there are any, or empty when `forgetCalls` or a later call ends it.
    func flowsToEnd(owner: UUID, isOpen: @Sendable () -> Bool) async -> [String]
    func forgetCalls(owner: UUID) async
}

/// What the DNS proxy's calls may ask: whether a name is blocked for a process, and who knows the active profile.
protocol DNSPolicyReading: Sendable {
    /// Another value whenever `dnsBlockDecision` may answer differently because the policy changed.
    var dnsBlockingRevision: UUID { get async }
    func dnsBlockDecision(name: String, aliases: [String]?, process: ProcessIdentity?, userID: UInt32?, loginSessionID: String?, bootID: String?) async
        -> DNSBlockDecision?
    /// Whether a rule hides from the monitor what this program has to do with the site `name`.
    func hidesLookup(of name: String, by identity: DNSQueryIdentity, bootID: String?) async -> Bool
    func activeProfileProvider() async -> (any ActiveProfileProviding)?
}

extension PolicyCoordinator: FlowAdmission, DNSPolicyReading {}
