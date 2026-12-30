import Foundation
import PolicyCore

// Why a connection is allowed, blocked or asked about: the rules in force now, asked about one program and server. An optional agent call
// (invariants.md X14). It answers for the caller's own connections, decides nothing and records nothing.

public struct ExplainRequest: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// The server's name. Without it only rules about programs, addresses and ports can match, and the name lookup is not explained.
    public var host: String?
    /// The server's address. Without it rules about addresses are left out (`ExplainReply.addressRulesChecked`).
    public var address: String?
    public var port: UInt16?
    public var transport: Transport
    /// nil asks about an outgoing connection.
    public var direction: Direction?
    /// The program, as the filter identifies a running one: its executable and, when its signature is valid, its identifiers. Nil asks about
    /// a program no rule names.
    public var process: ProcessIdentity?
    /// Whether the program's file carries Apple's own signature, as the asker found it. The service checks a running program itself; here there
    /// is only a path, and the answer decides nothing. Nil from an older client.
    public var isAppleProgram: Bool?
    /// The helper that opens the connection for the program (`ssh` for an editor), and whether Apple signed it. Rules can name it, and a
    /// program of Apple's is let through only when its helper is one too. Nil without a helper and from an older client.
    public var helper: ProcessIdentity?
    public var isAppleHelper: Bool?
    public init(
        host: String? = nil, address: String? = nil, port: UInt16? = 443, transport: Transport = .tcp, direction: Direction? = nil,
        process: ProcessIdentity? = nil, isAppleProgram: Bool? = nil, helper: ProcessIdentity? = nil, isAppleHelper: Bool? = nil
    ) {
        self.host = host
        self.address = address
        self.port = port
        self.transport = transport
        self.direction = direction
        self.process = process
        self.isAppleProgram = isAppleProgram
        self.helper = helper
        self.isAppleHelper = isAppleHelper
    }
}

/// What decides when no rule does and the mode is not asked either.
public enum ExplainedCause: String, Codable, Sendable {
    case blockEverything, protectionOff, ownTraffic, nameLookup, appleProgram
}
/// A verdict on the connection and what gave it.
public struct ExplainedVerdict: Codable, Equatable, Sendable {
    public var action: Action
    /// The rule that decided; nil when the mode or a switch did.
    public var rule: ExplainedRule?
    public var reason: String
    /// Nil when a rule or the mode decided, and from an older service.
    public var cause: ExplainedCause?
    public init(action: Action, rule: ExplainedRule? = nil, reason: String, cause: ExplainedCause? = nil) {
        self.action = action
        self.rule = rule
        self.reason = reason
        self.cause = cause
    }
}

/// Whether the DNS proxy answers the name itself, so the program never gets as far as a connection.
public struct ExplainedLookup: Codable, Equatable, Sendable {
    /// False when blocking by name is switched off: nothing is blocked at the lookup then.
    public var blockingEnabled: Bool
    public var blockedBy: ExplainedRule?
    /// What would block the name if `blockedBy`, or the list it belongs to, did not.
    public var otherwiseBlockedBy: ExplainedRule?
    /// The names the last lookup of the caller's user was seen to lead through (CNAME). Nil when none was seen, and from an older service: a
    /// name behind this one may still be blocked, which shows only when it is looked up.
    public var aliases: [String]?
    /// Which of `aliases` `blockedBy` and `otherwiseBlockedBy` name; nil when they name the asked name itself.
    public var blockedAlias: String?
    public var otherwiseBlockedAlias: String?
    public init(
        blockingEnabled: Bool, blockedBy: ExplainedRule? = nil, otherwiseBlockedBy: ExplainedRule? = nil, aliases: [String]? = nil,
        blockedAlias: String? = nil, otherwiseBlockedAlias: String? = nil
    ) {
        self.blockingEnabled = blockingEnabled
        self.blockedBy = blockedBy
        self.otherwiseBlockedBy = otherwiseBlockedBy
        self.aliases = aliases
        self.blockedAlias = blockedAlias
        self.otherwiseBlockedAlias = otherwiseBlockedAlias
    }
}

public struct ExplainReply: Codable, Equatable, Sendable {
    /// The saved configuration that was in force.
    public var revision: UInt64
    public var activeProfileID: String?
    public var mode: OperationMode
    /// Nil when the request has no name.
    public var lookup: ExplainedLookup?
    public var connection: ExplainedVerdict
    /// The verdict without the rule that decided, or without its whole blocklist. Nil when no rule decided.
    public var connectionOtherwise: ExplainedVerdict?
    /// Every rule that matches the connection, the ones that lost included.
    public var matching: [ExplainedRule]
    public var exceptions: [ExplainedException]
    public var addressRulesChecked: Bool
    public init(
        revision: UInt64, activeProfileID: String?, mode: OperationMode, lookup: ExplainedLookup?, connection: ExplainedVerdict,
        connectionOtherwise: ExplainedVerdict?, matching: [ExplainedRule], exceptions: [ExplainedException], addressRulesChecked: Bool
    ) {
        self.revision = revision
        self.activeProfileID = activeProfileID
        self.mode = mode
        self.lookup = lookup
        self.connection = connection
        self.connectionOtherwise = connectionOtherwise
        self.matching = matching
        self.exceptions = exceptions
        self.addressRulesChecked = addressRulesChecked
    }
}
