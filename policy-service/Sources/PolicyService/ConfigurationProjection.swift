import Foundation
import PolicyCore

/// Projects the stored configuration onto the policy the engine actually evaluates. Moved here from the daemon
/// host so the live service and the host agree. Flows do not yet carry profile IDs, so only the active profile's
/// rules (and unscoped rules) are admitted (`Policy.scoped(toProfile:)`).
public enum ConfigurationProjection {
    /// `additionalLocalNetworkAddresses` are the user's extra local-network ranges (setting `additionalLocalnetAddresses`).
    /// They are added to the policy's own `localNetworkAddresses`, which PolicyCore adds to its built-in set.
    public static func effectivePolicy(configuration: Configuration, activeProfileID: String?, additionalLocalNetworkAddresses: [String] = []) throws -> Policy
    {
        try configuration.validate()
        var policy = try configuration.policy(forProfile: activeProfileID).scoped(toProfile: activeProfileID)
        if !additionalLocalNetworkAddresses.isEmpty { policy.localNetworkAddresses = (policy.localNetworkAddresses ?? []) + additionalLocalNetworkAddresses }
        _ = try PolicyEngine(policy: policy)
        return policy
    }
    public static func effectiveMode(configuration: Configuration, activeProfileID: String?) -> OperationMode {
        if let id = activeProfileID, let profile = configuration.profiles.first(where: { $0.id == id }) { return profile.mode }
        return configuration.policy.mode ?? .interactive
    }
}
