import Foundation
import PolicyWire

/// The kernel-checked caller of one connection: its effective user and audit session when the listener accepted it. Every
/// message is checked against it, so a connection handed to another process or session is refused (invariants.md X06). The
/// one binding check for the three roles (DIP-SVC-04).
struct ConnectionBinding: Equatable, Sendable {
    let userID: UInt32
    let auditSession: Int32
    init(_ connection: NSXPCConnection) {
        userID = connection.effectiveUserIdentifier
        auditSession = connection.auditSessionIdentifier
    }
    /// The principal flows and prompts are owned by.
    var principal: AgentPrincipal { AgentPrincipal(userID: userID, sessionID: "audit-session:\(auditSession)") }
    /// Whether the message being handled arrived on a connection with the same user and audit session.
    func holdsForCurrentMessage() -> Bool {
        guard let current = NSXPCConnection.current() else { return false }
        return current.effectiveUserIdentifier == userID && current.auditSessionIdentifier == auditSession
    }
}

/// What every pinned listener shares (DIP-SVC-04): the lock, the stopping flag, the map of live connections, the role's code pin
/// set before a connection resumes, its exported interface, and the handlers. A role supplies its exported object, the state it
/// keeps per connection (`Entry`) and what to do when a connection ends.
final class PinnedConnections<Entry: Sendable>: @unchecked Sendable {
    let role: ServiceRole
    let pin: PeerCodePin
    private let lock = NSLock()
    private var stopping = false
    private var connections: [ObjectIdentifier: (NSXPCConnection, Entry)] = [:]

    init(role: ServiceRole, pin: PeerCodePin) {
        self.role = role
        self.pin = pin
    }
    func activate(_ listener: NSXPCListener) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { return }
        listener.activate()
    }
    /// Accepts no new connection from now on, invalidates the listener and every live connection, and returns their entries so the
    /// role can drain them.
    func beginShutdown(_ listener: NSXPCListener) -> [Entry] {
        lock.lock()
        stopping = true
        let entries = Array(connections.values)
        lock.unlock()
        listener.invalidate()
        for entry in entries { entry.0.invalidate() }
        return entries.map(\.1)
    }
    /// Pins and resumes `connection` with `exported` as its object. Refused (false) once shutdown began. When the connection is
    /// invalidated, `invalidated` runs at once and `ended` runs before the entry is forgotten; an interruption invalidates it.
    func accept(
        _ connection: NSXPCConnection, exported: AnyObject, entry: Entry, invalidated: (@Sendable () -> Void)? = nil,
        ended: (@Sendable () async -> Void)? = nil
    ) -> Bool {
        let id = ObjectIdentifier(connection)
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { return false }
        connections[id] = (connection, entry)
        connection.setCodeSigningRequirement(pin.requirement)
        switch role {
        case .agent:
            connection.exportedInterface = NSXPCInterface(with: AgentRPC.self)
            connection.remoteObjectInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        case .provider: connection.exportedInterface = NSXPCInterface(with: ProviderRPC.self)
        case .lifecycle: connection.exportedInterface = NSXPCInterface(with: LifecycleRPC.self)
        }
        connection.exportedObject = exported
        connection.invalidationHandler = { [weak self] in
            invalidated?()
            guard let ended else { return self?.forget(id) ?? () }
            Task {
                await ended()
                self?.forget(id)
            }
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        connection.resume()
        return true
    }
    private func forget(_ id: ObjectIdentifier) {
        lock.lock()
        connections.removeValue(forKey: id)
        lock.unlock()
    }
}
