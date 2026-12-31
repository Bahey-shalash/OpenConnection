import Foundation
import AgentClient
import PolicyCore
import PolicyWire

/// The only path to the service: a thin forwarding wrapper over the code-pinned `AgentClient`. The CLI reads no
/// configuration, key or data file itself.
public struct ClientService: ServiceAPI {
    public let client: AgentClient
    public init(client: AgentClient) { self.client = client }
    public var principal: AgentPrincipal { client.principal }
    public func revisions() async throws -> ConfigurationRevisions { try await client.configurationRevisions() }
    public func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot {
        try await client.configuration(with: includeBlocklistRules ? .all : .upTo(0))
    }
    public func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { try await client.updateConfiguration(change) }
    public func settings() async throws -> SettingsSnapshot { try await client.settings() }
    public func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions { try await client.updateSettings(change) }
    public func history() async throws -> UserHistorySnapshot { try await client.fetchHistory() }
    public func trafficConnections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { try await client.trafficConnections(query) }
    public func trafficTop(_ query: TrafficTopQuery) async throws -> [TrafficRank] { try await client.trafficTop(query) }
    public func trafficOverview() async throws -> TrafficOverview { try await client.trafficOverview() }
    public func activeProfile() async throws -> ActiveProfileState { try await client.activeProfile() }
    public func setActiveProfile(_ id: String?) async throws -> ActiveProfileState { try await client.setActiveProfile(id) }
    public func subscriptions() async throws -> [SubscriptionInfo] { try await client.subscriptions() }
    public func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult {
        try await client.updateSubscription(id: id, force: force)
    }
    public func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo {
        try await client.setSubscriptionSchedule(id: id, seconds: seconds)
    }
    public func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult {
        try await client.recryptConfiguration(expectedRevision: expectedRevision, newKeyIdentifier: newKeyIdentifier)
    }
    public func logCategories() async throws -> [LogCategoryInfo] { try await client.logCategories() }
    public func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo] { try await client.setLogCategory(name: name, level: level) }
    public func dnsMetrics() async throws -> DNSMetricsSnapshot { try await client.dnsMetrics() }
    public func dnsLog(_ filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult { try await client.dnsLog(filter: filter, limit: limit) }
    public func trafficGeoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary { try await client.trafficGeoSummary(query) }
    public func trafficDestinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] { try await client.trafficDestinations(query) }
    public func acceptStatisticsRollback() async throws -> TrafficStoreStatus { try await client.acceptStatisticsRollback() }
    public func filterVerification() async throws -> FilterVerificationStatus { try await client.filterVerification() }
    public func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus { try await client.subscriptionStoreStatus() }
    public func trafficNewActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity { try await client.trafficNewActivity(query) }
    public func explain(_ request: ExplainRequest) async throws -> ExplainReply { try await client.explain(request) }
    public func proposeRule(_ proposal: RuleProposal) async throws -> RuleProposalResult { try await client.proposeRule(proposal) }
    public func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult { try await client.eraseHistory(includeRuleUsage: includeRuleUsage) }
}

public enum ServiceConnector {
    /// How the service classifies this tool: never as a direct client, which only the app is (`SignedAppOriginClassifier`).
    static func ownOrigin(_ classifier: any ClientOriginClassifying = ProcessAncestryClassifier()) -> ClientOrigin {
        let origin = classifier.origin(ofProcess: getpid())
        return origin == .direct ? .terminal : origin
    }
    /// Builds the pinned client from explicit options. A pin is required: either developer team plus bundle identifier,
    /// or an exact code-directory hash. There is no default that would accept an arbitrary peer.
    public static func makeConfiguration(_ options: ConnectionOptions) throws -> AgentServiceConfiguration {
        // Before the service name: a hash typed wrong also switches the installed service off, and that is not what to report.
        if let hash = options.codeHash { _ = try codeHashBytes(hash) }
        guard let name = options.serviceName, !name.isEmpty else {
            throw CLIError.usage("no service named; use --service <mach name> or OPENCONNECTION_SERVICE")
        }
        let pin: PeerCodePin
        do {
            if let hash = options.codeHash {
                pin = try .codeDirectoryHash(codeHashBytes(hash))
            } else if let team = options.team, let bundle = options.bundleIdentifier {
                pin = try .developer(team: team, bundleIdentifier: bundle)
            } else {
                throw CLIError.usage("no service identity pinned; give --team and --bundle-id, or --code-hash (or the OPENCONNECTION_* variables)")
            }
            return try AgentServiceConfiguration(serviceName: name, peerPin: pin, privileged: options.privileged, timeoutSeconds: options.timeoutSeconds)
        } catch let error as CLIError { throw error } catch { throw CLIError.usage("invalid service identity or name (\(error))") }
    }
    /// 40 ASCII hex digits as 20 bytes. Anything else, including non-ASCII text, is a usage error (BUG-CLI-02): the digits are
    /// checked as bytes before they are paired, so no pair can run past the end of the text.
    public static func codeHashBytes(_ hash: String) throws -> Data {
        let ascii = Array(hash.utf8)
        let hexDigits = Set("0123456789abcdefABCDEF".utf8)
        guard ascii.count == 40, ascii.allSatisfy({ hexDigits.contains($0) }) else { throw CLIError.usage("--code-hash needs 40 hex digits") }
        var bytes = Data()
        for index in stride(from: 0, to: 40, by: 2) {
            guard let byte = UInt8(String(decoding: ascii[index..<(index + 2)], as: UTF8.self), radix: 16) else {
                throw CLIError.usage("--code-hash needs 40 hex digits")
            }
            bytes.append(byte)
        }
        return bytes
    }
    public static func connect(_ options: ConnectionOptions) throws -> any ServiceAPI {
        ClientService(client: try AgentClient(configuration: try makeConfiguration(options)))
    }
}
