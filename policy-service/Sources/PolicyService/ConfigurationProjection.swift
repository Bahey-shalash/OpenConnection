import Foundation
import PolicyCore

/// A configuration and the policy the engine evaluates for it, both validated (`ConfigurationProjection.project`).
struct ProjectedConfiguration: Sendable {
    let saved: ValidatedConfiguration
    let effective: CompiledPolicy
    var configuration: Configuration { saved.configuration }
}

/// Projects the stored configuration onto the policy the engine actually evaluates. Moved here from the daemon
/// host so the live service and the host agree. Flows do not yet carry profile IDs, so only the active profile's
/// rules (and unscoped rules) are admitted (`Policy.scoped(toProfile:)`).
public enum ConfigurationProjection {
    /// `additionalLocalNetworkAddresses` are the user's extra local-network ranges (setting `additionalLocalnetAddresses`).
    /// They are added to the policy's own `localNetworkAddresses`, which PolicyCore adds to its built-in set.
    public static func effectivePolicy(configuration: Configuration, activeProfileID: String?, additionalLocalNetworkAddresses: [String] = []) throws -> Policy
    {
        try project(
            configuration, activeProfileID: activeProfileID, additionalLocalNetworkAddresses: additionalLocalNetworkAddresses, options: PolicyEngine.Options()
        ).effective.policy
    }

    /// Both halves of a change, each checked once: the configuration as it will be saved, and the policy it gives, ready for the engine.
    /// With a long blocklist each check takes a noticeable part of a second, so neither is made again further on.
    static func project(
        _ configuration: Configuration, activeProfileID: String?, additionalLocalNetworkAddresses: [String], options: PolicyEngine.Options
    ) throws -> ProjectedConfiguration {
        let saved = try configuration.validated()
        var policy = try saved.configuration.policy(forProfile: activeProfileID).scoped(toProfile: activeProfileID)
        // The filter is switched off in the settings alone, where the app shows it. An older backup could bring a second switch with the rules.
        policy.filterEnabled = nil
        if !additionalLocalNetworkAddresses.isEmpty { policy.localNetworkAddresses = (policy.localNetworkAddresses ?? []) + additionalLocalNetworkAddresses }
        let effective = try PolicyValidator.validate(policy, options: options)
        // Here and not at the next connection, which would wait for it.
        effective.prepare()
        return ProjectedConfiguration(saved: saved, effective: effective)
    }
    public static func effectiveMode(configuration: Configuration, activeProfileID: String?) -> OperationMode {
        if let id = activeProfileID, let profile = configuration.profiles.first(where: { $0.id == id }) { return profile.mode }
        return configuration.policy.mode ?? .interactive
    }
}
