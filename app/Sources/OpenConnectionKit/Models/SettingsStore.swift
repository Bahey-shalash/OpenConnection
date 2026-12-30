import Foundation
import Observation
import SwiftUI

/// The app's settings and the rule editing lock that follows them. Whoever keeps them on disk or at the service hears every change.
@MainActor @Observable public final class SettingsStore {
    public var settings: AppSettings {
        didSet {
            editingLocked = !settings.security.allowRuleEditing
            onChange?()
            if settings.dns != oldValue.dns { onDNSChange?() }
            if settings.hotKeys != oldValue.hotKeys { onHotKeysChange?() }
        }
    }
    /// Set by settings (Security > Allow rule editing). Rule edits throw while this is true.
    public var editingLocked: Bool
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called after the DNS settings changed, whoever changed them.
    @ObservationIgnored var onDNSChange: (() -> Void)?
    /// Called after the global shortcuts changed, whoever changed them.
    @ObservationIgnored var onHotKeysChange: (() -> Void)?
    /// What was typed for a backup DNS server whose tick was taken away, by profile ID ("" for all profiles). Ticking again brings it back.
    @ObservationIgnored private var removedBackupServers: [String: DNSResolverChoice] = [:]
    /// Folds of the settings and System pages that are open, so they stay so while another page shows.
    public var openFolds: Set<String> = []

    public init(_ settings: AppSettings) {
        self.settings = settings
        editingLocked = !settings.security.allowRuleEditing
    }

    /// The binding of one fold, by a name of its page.
    func fold(_ name: String) -> Binding<Bool> {
        Binding(get: { self.openFolds.contains(name) }, set: { if $0 { self.openFolds.insert(name) } else { self.openFolds.remove(name) } })
    }

    /// Every choice as it was at the start. What already happened once stays so: the welcome tour, and the lists that came with the app, or the ones the
    /// person deleted would come back.
    func restoreDefaults() {
        var fresh = AppSettings()
        fresh.general.welcomeShown = settings.general.welcomeShown
        fresh.general.builtInBlocklistsInstalled = settings.general.builtInBlocklistsInstalled
        settings = fresh
    }

    /// Ticks or unticks the backup DNS server, of one profile when `profile` names it, without losing what was typed.
    func useBackupServer(_ on: Bool, profile: String? = nil) {
        let current = profile.map { settings.dns.profileResolvers[$0]?.secondary } ?? settings.dns.secondary
        if !on, let current { removedBackupServers[profile ?? ""] = current }
        let next = on ? current ?? removedBackupServers[profile ?? ""] ?? DNSResolverChoice.secondaryDefault : nil
        if let profile { settings.dns.profileResolvers[profile]?.secondary = next } else { settings.dns.secondary = next }
    }
}

extension DNSSettings {
    /// Why this exception cannot be added, said while it is typed; nil when it can.
    func exceptionProblem(domain: String, plainServer: String, profileID: String?) -> String? {
        var copy = self
        do {
            try copy.addException(domain: domain, plainServer: plainServer, profileID: profileID)
            return nil
        } catch { return errorText(error) }
    }
}
