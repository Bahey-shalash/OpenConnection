import Foundation
import PolicyCore

// A rule that a program suggests and the owner decides about in the app. An optional agent call (invariants.md X14), open to every pinned
// client: until the owner allows it, the rule is off and decides nothing.

public struct RuleProposal: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// Allow or deny.
    public var action: Action
    /// The server by name or by address: one of the two.
    public var host: String?
    /// Whether the names below `host` belong to the rule as well; nil means no.
    public var includeSubdomains: Bool?
    public var address: String?
    /// Nil means every port, or TCP and UDP both.
    public var port: UInt16?
    public var transport: Transport?
    /// The program the rule is about; nil means every program of the caller's user.
    public var process: ProcessIdentity?
    public init(
        action: Action, host: String? = nil, includeSubdomains: Bool? = nil, address: String? = nil, port: UInt16? = nil, transport: Transport? = nil,
        process: ProcessIdentity? = nil
    ) {
        self.action = action
        self.host = host
        self.includeSubdomains = includeSubdomains
        self.address = address
        self.port = port
        self.transport = transport
        self.process = process
    }
}

public struct RuleProposalResult: Codable, Equatable, Sendable {
    /// The suggested rule: a new one, or the one that waits already and says the same.
    public var ruleID: String
    public var revision: UInt64
    public init(ruleID: String, revision: UInt64) {
        self.ruleID = ruleID
        self.revision = revision
    }
}

extension Rule {
    /// How the service names a suggested rule. The app gives it an ordinary ID when the owner allows it.
    public static let proposalIDPrefix = "proposed-"
    /// Suggested by a program and still waiting for the owner.
    public var isWaitingProposal: Bool { enabled == false && id.hasPrefix(Self.proposalIDPrefix) }
}
