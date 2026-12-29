import Foundation
import PolicyCore
import PolicyWire

/// What is written to the encrypted state file. Versioned by `schema`.
struct ServiceState: Codable, Equatable {
    /// The only schema this build reads and writes.
    static let schemaVersion = 1
    var schema = ServiceState.schemaVersion
    var activeProfileID: String?
    var source: ActiveProfileSource = .startup
    var changedAt: Date?
    var network: NetworkStatus?
    /// The boot the service last ran in. nil in a file written before this was kept.
    var bootID: String?
}
