import Foundation
import PolicyWire

/// What the service answers about programs and the rules that decide about them.
extension AgentClient {
    /// What programs other than the app did or tried, latest first.
    public func programAccessLog() async throws -> [ProgramAccessEntry] {
        try await call { proxy, reply in Self.optional(proxy.programAccessLog?(withReply: reply), else: reply) }
    }
    /// Why a connection is allowed, blocked or asked about, by the rules in force now.
    public func explain(_ request: ExplainRequest) async throws -> ExplainReply {
        let payload = try WireCoding.encoder.encode(request)
        return try await call { proxy, reply in Self.optional(proxy.explain?(payload: payload, withReply: reply), else: reply) }
    }
    /// Suggests a rule. It decides nothing until the owner allows it in the app.
    public func proposeRule(_ proposal: RuleProposal) async throws -> RuleProposalResult {
        let payload = try WireCoding.encoder.encode(proposal)
        return try await call { proxy, reply in Self.optional(proxy.proposeRule?(payload: payload, withReply: reply), else: reply) }
    }
}
