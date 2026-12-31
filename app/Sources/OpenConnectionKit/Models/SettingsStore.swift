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
    /// What the file held when the app started. Any program of the user can have written that, so only what differs from it is known to be the
    /// person's choice.
    @ObservationIgnored private let atLaunch: AppSettings
    /// Set by settings (Security > Allow rule editing). Rule edits throw while this is true.
    public var editingLocked: Bool
    @ObservationIgnored var onChange: (() -> Void)?
    /// Called after the DNS settings changed, whoever changed them.
    @ObservationIgnored var onDNSChange: (() -> Void)?
    /// Called after the global shortcuts changed, whoever changed them.
    @ObservationIgnored var onHotKeysChange: (() -> Void)?
    /// What was typed for a backup DNS server whose tick was taken away, by profile ID ("" for all profiles). Ticking again brings it back.
    @ObservationIgnored private var removedBackupServers: [String: DNSResolverChoice] = [:]
    /// The server of its own a profile had before it was set to something else, by profile ID.
    @ObservationIgnored private var removedProfileServers: [String: DNSProfileResolver] = [:]
    /// The extra address, port and pin of a server of one's own while a public one is chosen, by the place of its editor.
    @ObservationIgnored private var ownServerFields: [String: DNSResolverChoice] = [:]
    /// Folds of the settings and System pages that are open, so they stay so while another page shows.
    public var openFolds: Set<String> = []
    /// macOS was told not to show this app's notifications, so the ones ticked in Settings do not arrive.
    public private(set) var notificationsRefused = false
    /// Asks macOS about that. Set by the composition root.
    @ObservationIgnored var readsNotificationsRefused: () async -> Bool = { false }
    func refreshNotificationPermission() async { notificationsRefused = await readsNotificationsRefused() }

    public init(_ settings: AppSettings) {
        self.settings = settings
        atLaunch = settings
        editingLocked = !settings.security.allowRuleEditing
    }

    /// The settings for a service that holds none yet.
    var firstServiceSettings: AppSettings { settings.asFirstServiceSettings(atLaunch: atLaunch) }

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
        // Set up by the app for the DNS proxy, and no choice of the person: without it the proxy would have no settings until the next start.
        fresh.dnsProxy = settings.dnsProxy
        settings = fresh
    }

    /// Picks a public server from the list, or one's own with nil. A public one must not take along what was typed for one's own: nothing
    /// shows it there, and the pin or address of another server would stop every lookup.
    func choose(server name: String?, for choice: inout DNSResolverChoice, at place: String) {
        guard let name else {
            if choice.preset != nil, let own = ownServerFields[place] {
                (choice.port, choice.spkiBase64, choice.bootstrapAddress) = (own.port, own.spkiBase64, own.bootstrapAddress)
            }
            choice.preset = nil
            return
        }
        guard let preset = DNSPresets.all.first(where: { $0.name == name }) else { return }
        if choice.preset == nil { ownServerFields[place] = choice }
        (choice.preset, choice.port, choice.spkiBase64, choice.bootstrapAddress) = (name, nil, "", nil)
        if !preset.protocols.contains(choice.dnsProtocol) { choice.dnsProtocol = preset.protocols[0] }
    }

    /// Sets what a profile does to DNS. A server of its own that was typed comes back when the profile is set to use one again.
    func setDNSMode(_ mode: DNSProfileMode, forProfile id: String) {
        if let own = settings.dns.profileResolvers[id] { removedProfileServers[id] = own }
        settings.dns.setMode(mode, forProfile: id)
        if mode == .ownResolver, let own = removedProfileServers[id] { settings.dns.profileResolvers[id] = own }
    }

    /// Ticks or unticks the backup DNS server, of one profile when `profile` names it, without losing what was typed.
    func useBackupServer(_ on: Bool, profile: String? = nil) {
        let current = profile.map { settings.dns.profileResolvers[$0]?.secondary } ?? settings.dns.secondary
        if !on, let current { removedBackupServers[profile ?? ""] = current }
        let next = on ? current ?? removedBackupServers[profile ?? ""] ?? DNSResolverChoice.secondaryDefault : nil
        if let profile { settings.dns.profileResolvers[profile]?.secondary = next } else { settings.dns.secondary = next }
    }
}

extension AppSettings {
    /// These settings as a service without any receives them. The local file is the user's, so any of their programs can write it: what it held
    /// at launch only decides how the app looks. Everything else starts as on a new Mac, except for what was changed since the launch. What programs
    /// may do, editing by other users and a filter that is off are never taken over.
    func asFirstServiceSettings(atLaunch: AppSettings) -> AppSettings {
        var result = (try? AppSettings().applyingChanges(from: atLaunch, to: self)) ?? AppSettings()
        result.dns.profileResolvers = dns.profileResolvers.filter { atLaunch.dns.profileResolvers[$0.key] != $0.value }
        result.takeAppearance(from: self)
        // The app may have been quit between the welcome and the permission. A program that wrote this could only have ads blocked.
        result.general.adListWanted = general.adListWanted
        result = result.keepingProgramAccess(of: AppSettings())
        result.security.allowGlobalRuleEditing = false
        result.general.filterEnabled = true
        result.general.filterResumesAt = nil
        return result
    }
    /// What the file may decide: display, sounds and shortcuts. Nothing here changes what is let through, recorded, asked or reported.
    private mutating func takeAppearance(from other: AppSettings) {
        hotKeys = other.hotKeys
        general.showMenuBarExtra = other.general.showMenuBarExtra
        general.welcomeShown = other.general.welcomeShown
        controlCenter.numericRates = other.controlCenter.numericRates
        controlCenter.flashOnBlocked = other.controlCenter.flashOnBlocked
        controlCenter.rateUnit = other.controlCenter.rateUnit
        controlCenter.menuBarStyle = other.controlCenter.menuBarStyle
        controlCenter.clickSwitchesProtection = other.controlCenter.clickSwitchesProtection
        monitor.hierarchy = other.monitor.hierarchy
        monitor.range = other.monitor.range
        monitor.sort = other.monitor.sort
        monitor.floatOnTop = other.monitor.floatOnTop
        monitor.refreshSeconds = other.monitor.refreshSeconds
        monitor.showLog = other.monitor.showLog
        monitor.myLocation = other.monitor.myLocation
        alert.alwaysShowPortDetails = other.alert.alwaysShowPortDetails
        notifications.soundName = other.notifications.soundName
    }
    /// These settings with every field that differs between `old` and `new` taken from `new`, and of a list only the entries `old` did not have.
    /// It goes by the saved form, so a setting added later is covered without a line here.
    private func applyingChanges(from old: AppSettings, to new: AppSettings) throws -> AppSettings {
        func same(_ a: Any?, _ b: Any?) -> Bool { a as? NSObject == b as? NSObject }
        func added(_ value: Any?, to before: Any?) -> Any? {
            guard let list = value as? [Any], let known = before as? [Any] else { return value }
            return list.filter { entry in !known.contains { same($0, entry) } }
        }
        let (before, after) = (try old.savedSections(), try new.savedSections())
        var result = try savedSections()
        for (section, value) in after where !same(value, before[section]) {
            guard let fields = value as? [String: Any], let known = before[section] as? [String: Any], var target = result[section] as? [String: Any] else {
                result[section] = value
                continue
            }
            for name in Set(fields.keys).union(known.keys) where !same(fields[name], known[name]) {
                target[name] = added(fields[name], to: known[name])
            }
            result[section] = target
        }
        return try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: result))
    }
    func savedSections() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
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
