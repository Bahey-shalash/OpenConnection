import Foundation

// Process lifecycle events from the Endpoint Security system extension (27 October 2026). Original design. The tracker
// and the listener are in PolicyService (`ProcessLifecycle.swift`).

public struct ProcessLifecycleEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case exec, exit }
    public var kind: Kind
    /// The `audit_token_t` of the process image as Endpoint Security reported it. For an exec, the token of the new image.
    public var auditToken: Data
    /// exec: the executable path of the new image.
    public var path: String?
    public var signingID: String?
    public var teamID: String?
    public var cdHash: Data?
    public var isPlatformBinary: Bool?
    public var codeSigningFlags: UInt32?
    /// exit: the raw wait status.
    public var exitStatus: Int32?
    /// Endpoint Security's per-event-type sequence number, to count gaps.
    public var sequence: UInt64?
    public init(
        kind: Kind, auditToken: Data, path: String? = nil, signingID: String? = nil, teamID: String? = nil, cdHash: Data? = nil, isPlatformBinary: Bool? = nil,
        codeSigningFlags: UInt32? = nil, exitStatus: Int32? = nil, sequence: UInt64? = nil
    ) {
        self.kind = kind
        self.auditToken = auditToken
        self.path = path
        self.signingID = signingID
        self.teamID = teamID
        self.cdHash = cdHash
        self.isPlatformBinary = isPlatformBinary
        self.codeSigningFlags = codeSigningFlags
        self.exitStatus = exitStatus
        self.sequence = sequence
    }
}

public struct ProcessLifecycleBatch: Codable, Equatable, Sendable {
    @RequestVersion public var version = WireVersion.lifecycle
    public static let maximumEvents = 512
    public var events: [ProcessLifecycleEvent]
    /// Events the extension had to drop since its last successful batch (full buffer, or a gap in ES sequence numbers).
    public var droppedEvents: UInt64
    public init(events: [ProcessLifecycleEvent], droppedEvents: UInt64 = 0) {
        self.events = events
        self.droppedEvents = droppedEvents
    }
}

/// Interface of the Endpoint Security extension's own listener role. It can report lifecycle events and nothing else.
@objc public protocol LifecycleRPC {
    func ready(withReply reply: @escaping @Sendable (Bool) -> Void)
    /// `ProcessLifecycleBatch` JSON (`WireCoding`). Replies with whether the batch was accepted.
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void)
}
