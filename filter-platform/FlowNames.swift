import Foundation

/// The name each connection has in the filter, the service and the history: macOS's identifier, or a new one when macOS uses an identifier
/// again. Two connections under one name would share a verdict and a history row.
///
/// The latest `capacity` identifiers are remembered, and an open connection's for as long as it is open.
struct FlowNames {
    private var names: [UUID: UUID] = [:]
    /// The remembered identifiers in a ring; `next` is the oldest.
    private var identifiers: [UUID] = []
    private var next = 0
    private let capacity: Int

    /// - Parameter capacity: more than the number of connections that can be open at once.
    init(capacity: Int = 12_000) { self.capacity = capacity }

    /// The name of the connection that has this identifier now.
    func name(of identifier: UUID) -> UUID { names[identifier] ?? identifier }

    /// Names a new connection. `earlier` is the one that had the identifier before.
    mutating func add(_ identifier: UUID, isOpen: (UUID) -> Bool) -> (name: UUID, earlier: UUID?) {
        if let earlier = names[identifier] {
            let name = UUID()
            names[identifier] = name
            return (name, earlier)
        }
        remember(identifier, isOpen: isOpen)
        return (identifier, nil)
    }
    private mutating func remember(_ identifier: UUID, isOpen: (UUID) -> Bool) {
        names[identifier] = identifier
        guard identifiers.count >= capacity else {
            identifiers.append(identifier)
            return
        }
        for _ in 0..<capacity where isOpen(name(of: identifiers[next])) { next = (next + 1) % capacity }
        names[identifiers[next]] = nil
        identifiers[next] = identifier
        next = (next + 1) % capacity
    }
}
