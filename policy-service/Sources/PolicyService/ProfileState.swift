import Foundation
import PolicyCore
import PolicyWire

/// What is written to the encrypted state file. Versioned by `schema`.
struct ServiceState: Codable, Equatable {
    /// The only schema this build reads and writes.
    static let schemaVersion = 1
    var schema = ServiceState.schemaVersion
    /// The profile without anybody's Focus, and where it came from. What an older build reads, which knows no `inputs`.
    var activeProfileID: String?
    var source: ActiveProfileSource = .startup
    var changedAt: Date?
    var network: NetworkStatus?
    /// The boot the service last ran in. nil in a file written before this was kept.
    var bootID: String?
    /// Everything that may choose the profile. nil in a file written before a Focus could.
    var inputs: ProfileInputs?
    /// The login session of each rule of `bootID` that ends with one and was deleted since (`LoginSessionRules.deleted`).
    var sessionRules: [String: String]?
}
