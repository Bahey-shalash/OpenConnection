import Foundation
import PolicyCore
import PolicyWire

// Validation of the enforced settings (`PolicyWire.ServiceSettings`): it needs the policy engine and the service's errors.

extension ServiceSettings {
    /// Fails on a range `PolicyEngine` would refuse, so a bad entry is rejected when the settings are saved rather than
    /// when the policy is next rebuilt.
    public func validateRanges() throws {
        guard additionalLocalRanges.count <= 1000 else { throw ServiceError.invalidConfiguration("Too many additional local network ranges") }
        guard !additionalLocalRanges.isEmpty else { return }
        do { _ = try PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: additionalLocalRanges)) } catch {
            throw ServiceError.invalidConfiguration("Invalid additional local network range")
        }
    }
    /// For settings already saved: removes each range `PolicyEngine` would refuse, and any beyond the limit, and returns what it
    /// removed, so one bad entry costs only itself and every other setting still applies (BUG-SVC-01).
    public mutating func dropInvalidRanges() -> [String] {
        guard (try? validateRanges()) == nil else { return [] }
        var kept: [String] = []
        var dropped: [String] = []
        for range in additionalLocalRanges {
            if kept.count < 1000, (try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [range]))) != nil {
                kept.append(range)
            } else {
                dropped.append(range)
            }
        }
        additionalLocalRanges = kept
        return dropped
    }
}
