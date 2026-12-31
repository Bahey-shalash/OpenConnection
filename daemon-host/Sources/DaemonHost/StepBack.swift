import PolicyCore
import PolicyWire

/// Whether going back to an earlier version would open a Mac its owner has closed. A service that keeps crashing takes the last change back, but
/// never Block Everything, Block mode or the protection itself: then the file stays, and what else the start leaves out has to do.
enum StepBack {
    /// Every place where Block mode is chosen has to say so in the earlier version too, whichever profile is active.
    static func opens(_ current: Configuration, _ earlier: Configuration) -> Bool {
        if current.policy.mode == .silentDeny, earlier.policy.mode != .silentDeny { return true }
        return current.profiles.contains { profile in
            profile.mode == .silentDeny && earlier.profiles.first { $0.id == profile.id }?.mode != .silentDeny
        }
    }

    /// Whether the settings stay as they are: also when the service would run the same with the earlier ones. The rest is the app's (how it looks, what
    /// it asked already), so it cannot have crashed the service, and nobody should be told to check what was lost.
    static func keeps(_ current: ServiceSettings, over earlier: ServiceSettings) -> Bool { current == earlier || opens(current, earlier) }

    static func opens(_ current: ServiceSettings, _ earlier: ServiceSettings) -> Bool {
        (current.blockAllTraffic && !earlier.blockAllTraffic) || (current.filterEnabled && !earlier.filterEnabled)
    }
}
