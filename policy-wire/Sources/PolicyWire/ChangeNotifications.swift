import Foundation

// Change push (28 October 2026). Original design, not a vendor protocol.
//
// A pinned agent client that wants to be told about changes exports an `AgentChangeReceiver` object on its own
// connection and calls `AgentRPC.subscribeToChanges`. The service then calls `serviceDidChange(payload:)` with a
// `ChangeNotification` whenever the configuration, settings, active profile, subscriptions, pending prompts, network
// or filter verification change. Notifications are hints: they are coalesced, they can be lost when a connection drops,
// and a client keeps polling `configurationRevisions` as the fallback. `sequence` increases with every notification
// the service sends, so a client can tell it missed one.

/// What changed. A client re-reads only the matching state.
public enum ChangeKind: String, Codable, CaseIterable, Sendable, Comparable {
    case configuration, settings, activeProfile, subscriptions, prompts, network, filterVerification
    public static func < (lhs: ChangeKind, rhs: ChangeKind) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A cheap summary delivered with every notification, computed for the receiving user.
public struct ChangeState: Codable, Equatable, Sendable {
    public var revisions: ConfigurationRevisions
    public var activeProfileID: String?
    /// Prompts waiting for this user (not other users').
    public var pendingPromptCount: Int
    public var filterMismatchCount: UInt64
    public init(revisions: ConfigurationRevisions, activeProfileID: String?, pendingPromptCount: Int, filterMismatchCount: UInt64 = 0) {
        self.revisions = revisions
        self.activeProfileID = activeProfileID
        self.pendingPromptCount = pendingPromptCount
        self.filterMismatchCount = filterMismatchCount
    }
}

public struct ChangeNotification: Codable, Equatable, Sendable {
    /// 0 in the reply of `subscribeToChanges` (the current state, nothing missed yet); then 1, 2, ... per hub.
    public var sequence: UInt64
    public var kinds: [ChangeKind]
    public var state: ChangeState?
    public init(sequence: UInt64, kinds: [ChangeKind], state: ChangeState? = nil) {
        self.sequence = sequence
        self.kinds = kinds
        self.state = state
    }
}

/// Exported by the client on its connection. The service never expects a reply.
@objc public protocol AgentChangeReceiver {
    /// `ChangeNotification` JSON (`WireCoding`).
    func serviceDidChange(payload: Data)
    /// `DNSPush` JSON (`WireCoding`), sent only to clients that called `AgentRPC.subscribeToDNS` (added 27 October 2026).
    /// Optional, so existing receivers keep compiling; a receiver that subscribes must implement it.
    @objc optional func dnsDidUpdate(payload: Data)
}
