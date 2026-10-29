import Foundation

/// Which addresses are on the local network, as the engine's "Local Network" destination decides it (parity spec rows 15 and 25): the
/// built-in set plus the policy's additional ranges. The engine's matcher, the service's map labels and the app's monitor all ask this type,
/// so a label or a filter cannot drift from what a "Local Network" rule matches (SRP-MDL-05, BUG-MDL-06, BUG-SVC-04).
public struct LocalNetwork: Sendable {
    private let additional: IPAddressSet?

    /// The built-in set alone.
    public static let builtIn = LocalNetwork(additional: nil)

    /// The built-in set plus `additionalRanges`: addresses, inclusive ranges (`a - b`) and CIDR blocks. An entry that is not valid is left
    /// out; `PolicyValidator` is what rejects it for a policy, and the service refuses it before it is saved.
    public init(additionalRanges: [String]) {
        let valid = additionalRanges.filter { Self.isValidRange($0) }
        additional = valid.isEmpty ? nil : try? IPAddressSet(valid)
    }

    init(additional: IPAddressSet?) { self.additional = additional }

    /// Whether a "Local Network" rule matches this remote address. False for text that is not an IP address.
    public func contains(_ address: String) -> Bool {
        guard let parsed = IPAddress(address) else { return false }
        return parsed.isBuiltInLocalNetwork || additional?.contains(address) == true
    }

    /// What the Monitor treats as local traffic: the local-network set, this machine (loopback) and the limited broadcast address.
    public func isLocalTraffic(_ address: String) -> Bool {
        guard let parsed = IPAddress(address) else { return false }
        return parsed.isBuiltInLocalNetwork || parsed.isLoopback || parsed.isBuiltInBroadcast || additional?.contains(address) == true
    }

    /// Whether `text` is one entry an additional local range may be: an address, an inclusive range or a CIDR block.
    public static func isValidRange(_ text: String) -> Bool { (try? IPAddressSet([text])) != nil }
}

/// The text form of an IP address the engine accepts for an IP destination (IPv4 dotted quad or IPv6, including the IPv4-mapped form).
public enum IPAddressSyntax {
    public static func isValid(_ text: String) -> Bool { IPAddress(text) != nil }
}
