import Foundation
import PolicyCore

/// The one choice of the first run: how much gets through without a word. It is made of settings that exist without it (what happens with a new
/// app, and whether apps from Apple need a rule), so whoever changes one of them has settings of their own and no third switch to look after.
///
/// Strict is Block mode and not Ask with an answer that refuses: the service enforces it while the app is closed, nobody is interrupted, and no
/// refusal turns into a rule. Apps from Apple are let through with it, or the Mac could not update itself, sync or show a sign-in page.
public enum FirewallPreset: CaseIterable, Sendable {
    case balanced, strict

    var mode: OperationMode {
        switch self {
        case .balanced: .silentAllow
        case .strict: .silentDeny
        }
    }
    /// The preset that these settings make up, or nil for settings of the person's own. With Balanced every app gets through, so whether Apple's
    /// need a rule makes no difference there.
    init?(mode: OperationMode, allowsApplePrograms: Bool) {
        switch mode {
        case .silentAllow: self = .balanced
        case .silentDeny where allowsApplePrograms: self = .strict
        case .silentDeny, .interactive: return nil
        }
    }
    var title: String {
        switch self {
        case .balanced: tr("Balanced")
        case .strict: tr("Strict")
        }
    }
    /// The choice the preset makes for apps nobody decided about, in the same words.
    var newApps: String { tr("Apps without a rule: %@", mode.shortTitle) }
    var summary: String {
        switch self {
        case .balanced: tr("Recommended. Everything works as usual, except what your lists or you block. No questions.")
        case .strict: tr("Only what you allowed gets through. No questions.")
        }
    }
    /// What still gets through, said before the person decides.
    var allowed: String {
        switch self {
        case .balanced: tr("Allowed: every app you did not block, new ones too.")
        case .strict: tr("Allowed: apps and services from Apple, looking up addresses, and what you allowed yourself.")
        }
    }
    var blocked: String {
        switch self {
        case .balanced: tr("Blocked: what is on your lists and what you blocked yourself.")
        case .strict: tr("Blocked until you allow it: every other app, including browsers, mail, backup and VPN apps that are not from Apple.")
        }
    }
    /// The name of the choice in the Edit menu, and what the strip says about it.
    var stepName: String {
        switch self {
        case .balanced: tr("Choose Balanced")
        case .strict: tr("Choose Strict")
        }
    }
    var news: String {
        switch self {
        case .balanced: tr("Balanced is on")
        case .strict: tr("Strict is on")
        }
    }
}

extension RuleRepository {
    /// The preset in force, from the settings that hold while no profile is active; nil when the person made settings of their own.
    var preset: FirewallPreset? { FirewallPreset(mode: policy.mode ?? .interactive, allowsApplePrograms: settings.general.allowApplePrograms) }

    /// Rules, groups, profiles and the mode are as on a Mac where OpenConnection was just installed. The lists that come with it do not count.
    var holdsNoRulesYet: Bool {
        // A new service lets new apps through. Before there is one, a policy asks, and nobody chose that.
        let isAsNew = policy.mode == .silentAllow || (!isRemote && mode == .interactive)
        let lists = Set(blocklists.map(\.id))
        return isAsNew && profiles.isEmpty && ruleGroups.isEmpty
            && policy.rules.rules(outside: lists).isEmpty
    }
    /// Nothing was decided here yet, so the first run may ask how strict to be. Someone with rules or settings is not asked.
    var isUnused: Bool { holdsNoRulesYet && settings.hasOnlyDefaultDecisions }

    /// Lists, the history, the filter switch and Block Everything stay as they are.
    func use(_ preset: FirewallPreset) throws {
        try guardEditing()
        // "Allow Apple's programs" is a setting, so a lock on the settings holds for it here as well.
        if preset == .strict, !settings.general.allowApplePrograms {
            guard settings.security.allowSettingsEditing else {
                throw StoreError.invalid(tr("Settings editing is turned off in Security. Re-enable it there."))
            }
            settings.general.allowApplePrograms = true
        }
        mode = preset.mode
    }
    /// What to say once `preset` is chosen. An active profile has a choice for new apps of its own, which stays in force.
    fileprivate func news(of preset: FirewallPreset) -> String {
        guard mode != preset.mode, let profile = profiles.first(where: { $0.id == activeProfileID }) else { return preset.news }
        return tr("%@ holds once the profile “%@” is off", preset.title, profile.name)
    }
}

extension AppSettings {
    /// Every setting that decides about connections, questions and names is as it comes. What only the looks depend on may differ.
    fileprivate var hasOnlyDefaultDecisions: Bool {
        let fresh = AppSettings()
        var general = general
        general.welcomeShown = fresh.general.welcomeShown
        general.builtInBlocklistsInstalled = fresh.general.builtInBlocklistsInstalled
        general.adListWanted = fresh.general.adListWanted
        general.showMenuBarExtra = fresh.general.showMenuBarExtra
        return general == fresh.general && alert == fresh.alert && security == fresh.security && profiles == fresh.profiles && dns == fresh.dns
    }
}

extension ChangeHistory {
    /// Chooses a preset, as one step that Undo takes back.
    func use(_ preset: FirewallPreset, in repository: RuleRepository) {
        do {
            try perform(preset.stepName, telling: { repository.news(of: preset) }) { try repository.use(preset) }
            onChange()
        } catch { say(errorText(error)) }
    }
}
