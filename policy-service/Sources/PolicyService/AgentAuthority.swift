import Foundation
import PolicyCore
import PolicyWire

/// Who calls on one agent connection, decided once when the connection was accepted, and what that caller may do and see. Every
/// capability handler of the endpoint receives this value (SRP-SVC-04), so the authority of all calls rests on one thing.
struct AgentAuthority: Sendable {
    /// The principal flows and prompts are owned by: the connection's user and audit session.
    let principal: AgentPrincipal
    /// The caller's standing and origin (`ConfigurationWriters`, `ClientOriginClassifying`).
    let actor: ConfigurationActor
    /// The source of the enforced settings the table is answered against; nil when the host runs no configuration service.
    let configuration: ConfigurationService?
    /// Where the calls of programs other than the app are written down.
    let accessLog: ProgramAccessLog?

    /// The table's answer for this caller against the enforced settings; the defaults when the host runs no configuration service.
    /// The handlers ask it for the operations the endpoint performs itself (subscriptions, log levels), after the subsystem is
    /// found, so a missing subsystem still answers `unavailable` (invariants.md X14). The configuration service checks its own
    /// operations under its lock, after the revision check (X18), and other users' rows go through `mayShowOthers`.
    func authorize(_ operation: AgentOperation) async throws {
        if let configuration {
            try await configuration.authorize(operation, as: actor)
        } else {
            try RequestAuthorizer(settings: ServiceSettings(), now: .distantPast).authorize(operation, as: actor)
        }
    }
    /// The same for a new online list, whose kind decides what it needs.
    func authorizeSubscription(_ kind: SubscriptionKindWire) async throws {
        if let configuration {
            try await configuration.authorizeSubscription(kind, as: actor)
        } else {
            try RequestAuthorizer(settings: ServiceSettings(), now: .distantPast).authorizeSubscription(kind, as: actor)
        }
    }
    /// Runs one call behind the origin gate: `body` begins only when a client of this origin may make the call. Whatever the gate looks at
    /// is written down for a program other than the app, with its end.
    func admitted(_ operation: AgentOperation, payload: Data? = nil, _ body: @Sendable () async throws -> Data) async throws -> Data {
        guard actor.origin != .direct else { return try await recordingPermission(operation, body) }
        guard operation.authority.originCheck != .none else { return try await body() }
        let changes = operation == .updateConfiguration ? payload.flatMap { try? AgentPayload.decode(ConfigurationChange.self, $0).operationNames } : nil
        do {
            if let configuration {
                try await configuration.authorizeOrigin(of: operation, as: actor)
            } else {
                try RequestAuthorizer(settings: ServiceSettings(), now: .distantPast).authorizeOrigin(of: operation, as: actor)
            }
            let reply = try await body()
            accessLog?.note(operation, by: actor, changes: changes, outcome: .done)
            return reply
        } catch {
            let refused = ServiceReplyError.wire(for: error) == ServiceReplyError.unauthorized.wire
            accessLog?.note(operation, by: actor, changes: changes, outcome: refused ? .refused : .failed)
            throw error
        }
    }
    /// The app's own calls: only a change of what programs may do is written down.
    private func recordingPermission(_ operation: AgentOperation, _ body: () async throws -> Data) async throws -> Data {
        guard operation == .updateSettings, let accessLog, let configuration else { return try await body() }
        let before = ProgramAccessEntry.Permission(await configuration.enforcedSettings())
        let reply = try await body()
        let after = ProgramAccessEntry.Permission(await configuration.enforcedSettings())
        if after != before { accessLog.note(operation, by: actor, outcome: .done, permitted: after) }
        return reply
    }
    /// Whether the rows of programs that run as root or under a service account (`SystemAccounts`) are shown with the caller's own. No setting
    /// decides it: "Hide my connections from other users" protects people, and nobody but an administrator answers for these programs.
    var seesSystemAccounts: Bool { actor.isAdministrator }
    /// Other users' connections, DNS entries and rule counts: only when asked for, and only as `RequestAuthorizer.mayShowOtherUsers`
    /// allows (a writer, while "Hide my connections from other users" is off). Never without a configuration service.
    func mayShowOthers(_ requested: Bool?) async -> Bool {
        guard requested == true, let configuration else { return false }
        return await configuration.mayShowOtherUsers(as: actor)
    }
}

/// The JSON of the agent calls (`WireCoding`): a request that does not decode is `invalid("Malformed request")`.
enum AgentPayload {
    static func decode<T: Decodable>(_ type: T.Type, _ payload: Data) throws -> T {
        do { return try WireCoding.decoder.decode(type, from: payload) } catch { throw ServiceReplyError.invalid("Malformed request") }
    }
    static func encode(_ value: some Encodable) throws -> Data { try WireCoding.encoder.encode(value) }
}

/// The subsystem a call needs, or `unavailable` when the host runs without it (invariants.md X14).
func available<Subsystem>(_ subsystem: Subsystem?) throws -> Subsystem {
    guard let subsystem else { throw ServiceReplyError.unavailable }
    return subsystem
}
