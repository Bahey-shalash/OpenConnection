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

    /// The table's answer for this caller against the enforced settings; the defaults when the host runs no configuration service.
    /// The handlers ask it for the operations the endpoint performs itself (subscriptions, log levels), after the subsystem is
    /// found, so a missing subsystem still answers `unavailable` (invariants.md X14). The configuration service checks its own
    /// operations under its lock, after the revision check (X18), and other users' rows go through `mayShowOthers`.
    func authorize(_ operation: AgentOperation) async throws {
        if let configuration {
            try await configuration.authorize(operation, as: actor)
        } else {
            try RequestAuthorizer(settings: ServiceSettings()).authorize(operation, as: actor)
        }
    }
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
