import Clocks
import FileSystemPort
import Foundation
import Observation
import PolicyCore
import PolicyWire

public enum BackupError: Error, Equatable, CustomStringConvertible, Sendable {
    case unreadable(String), notAuthorized, changedSinceReview, tooLarge, refused(String), notJSON(String)
    public var description: String {
        switch self {
        case .unreadable(let m): tr("This file cannot be read. Choose another one. (%@)", m)
        case .notAuthorized: tr("Administrator permission was not given. Nothing was changed.")
        case .changedSinceReview: tr("The rules changed since you chose the file. Choose it again to review the result.")
        case .tooLarge: tr("That file is larger than a backup can be.")
        case .refused(let m): m
        case .notJSON(let kind):
            tr("This file is in a format OpenConnection does not read: %@. Only .lsbackup files in the JSON format are supported.", kind)
        }
    }
}

/// A protected setting whose value in the file differs from the one in force. A file never changes these unless the user agrees.
public struct BackupSettingChange: Identifiable, Equatable, Sendable {
    public let id: String
    /// The settings label (a catalog key).
    public let title: String
    /// The value in force and the file's value, as catalog keys ("On", "Off", or the name of a choice).
    public let current: String
    public let backup: String
}

extension AppSettings {
    /// The switches that weaken or turn off a protection: the filter, the kill switch, Apple programs, the `security` switches and the
    /// recording of the connection history, which decides what about you is written to disk. What programs may do
    /// is not among them: no file changes that (`keepingProgramAccess`).
    static var protectedSwitches: [(id: String, title: String, path: WritableKeyPath<AppSettings, Bool>)] {
        [
            ("general.filterEnabled", "Network filter", \.general.filterEnabled),
            ("general.blockAllTraffic", "Block All Traffic", \.general.blockAllTraffic),
            ("general.allowApplePrograms", "Allow Apple apps automatically", \.general.allowApplePrograms),
            ("security.allowRuleEditing", "Allow rule editing", \.security.allowRuleEditing),
            ("security.allowProfileSwitching", "Allow profile switching", \.security.allowProfileSwitching),
            ("security.allowSettingsEditing", "Allow settings editing", \.security.allowSettingsEditing),
            ("security.allowGlobalRuleEditing", "Allow global rule editing", \.security.allowGlobalRuleEditing),
            ("security.hideConnectionsFromOtherUsers", "Hide my connections from other users", \.security.hideConnectionsFromOtherUsers),
            ("security.filterVerification", "Verify the filter against the service's decisions", \.security.filterVerification),
            ("monitor.recordHistory", "Record connection history", \.monitor.recordHistory)
        ]
    }
    /// These settings with the protected switches, and the choice of what the filter does without a decision, taken from `current`.
    func keepingProtectedSwitches(of current: AppSettings) -> AppSettings {
        var result = self
        for item in Self.protectedSwitches { result[keyPath: item.path] = current[keyPath: item.path] }
        // The end of a pause belongs to the filter switch: a file's missing end would make the pause in force last for good.
        result.general.filterResumesAt = current.general.filterResumesAt
        result.general.filterFailMode = current.general.filterFailMode
        result.general.filterDamagedStateDefault = current.general.filterDamagedStateDefault
        return result
    }

    /// What these settings (in force) become when those of a file, `carried`, are taken. The protected switches stay unless the person agreed.
    func taking(_ carried: AppSettings, protectedToo: Bool) -> AppSettings {
        var result = (protectedToo ? carried : carried.keepingProtectedSwitches(of: self)).keepingProgramAccess(of: self)
        // What the DNS proxy runs with is written by this Mac from the DNS settings. A file's text would replace it where nobody sees it.
        result.dnsProxy = dnsProxy
        return result
    }

    /// Every protected setting whose value differs between these settings (in force) and `other` (a file's).
    func protectedChanges(to other: AppSettings) -> [BackupSettingChange] {
        let onOff = { (value: Bool) in value ? "On" : "Off" }
        var changes = Self.protectedSwitches.compactMap { item -> BackupSettingChange? in
            let now = self[keyPath: item.path]
            let theirs = other[keyPath: item.path]
            return now == theirs ? nil : BackupSettingChange(id: item.id, title: item.title, current: onOff(now), backup: onOff(theirs))
        }
        // Not a switch, but a file can weaken it just the same: back from blocking to allowing without a decision.
        let now = general.filterFailMode
        let theirs = other.general.filterFailMode
        if now != theirs {
            changes.append(
                BackupSettingChange(
                    id: "general.filterFailMode", title: "Without a decision", current: Self.failModeLabel(now), backup: Self.failModeLabel(theirs)))
        }
        let damagedNow = general.filterDamagedStateDefault
        let damagedTheirs = other.general.filterDamagedStateDefault
        if damagedNow != damagedTheirs {
            changes.append(
                BackupSettingChange(
                    id: "general.filterDamagedStateDefault", title: "If the saved state is damaged", current: Self.damagedDefaultLabel(damagedNow),
                    backup: Self.damagedDefaultLabel(damagedTheirs)))
        }
        return changes
    }

    /// The name of the damaged-state default as the Security settings show it.
    static func damagedDefaultLabel(_ value: FilterDamagedDefault?) -> String {
        switch value {
        case nil, .allow?, .unknown?: "Let connections pass"
        case .block?: "Block until protection runs"
        }
    }

    /// The name of a fail mode as the General settings show it (a catalog key).
    static func failModeLabel(_ mode: FilterFailMode) -> String {
        switch mode {
        case .allow: "Allow the connection"
        case .denyOnOverload: "Block only when overloaded"
        case .denyAll: "Block the connection"
        case .unknown(let text): text
        }
    }
}

/// What the finished wizard page shows.
public struct BackupOutcome: Equatable, Sendable {
    public var success: Bool
    public var message: String
    public var copyPath: String?
}

/// What a file dropped on the settings turns out to be.
public enum DroppedFile: Equatable, Sendable {
    /// Written by "Save Rules and Settings…".
    case rulesAndSettings
    /// A blocklist policy file, with its lists beside it.
    case policy
    /// Anything else is for the restore wizard, which says what is wrong with a file it cannot read.
    case backup

    init(_ data: Data) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if data.count <= LSBackup.maximumBytes, (try? decoder.decode(PersistedState.self, from: data)) != nil {
            self = .rulesAndSettings
        } else if let keys = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], keys["lists"] != nil, keys["mode"] != nil {
            self = .policy
        } else {
            self = .backup
        }
    }
}

/// What "Load Rules and Settings…" replaced, so that it can be said and taken back.
public struct LoadedRules: Equatable, Sendable {
    public let fileName: String
    public let rulesBefore: Int
    public let rulesAfter: Int
    /// The file also turned a protection on or off.
    public let changedProtection: Bool
}

/// The restore and export flow. The restore wizard offers no options: no password, no user mapping, no extra switches.
@MainActor @Observable public final class BackupController {
    public enum Page: Equatable, Sendable { case chooseFile, review, finished }
    public private(set) var page: Page = .chooseFile
    public private(set) var fileName: String?
    public private(set) var preview: LSBackupImportResult?
    public private(set) var busy = false
    public private(set) var outcome: BackupOutcome?
    public private(set) var error: String?
    /// Protected switches the chosen file would change. Empty when the file carries no settings or they match.
    public private(set) var settingChanges: [BackupSettingChange] = []
    /// The file's other settings differ from the current ones. They are restored with the rules.
    public private(set) var otherSettingsChange = false
    /// The user agreed to take the protected switches from the file. Off for every new file.
    public var applyProtectedSettings = false
    public private(set) var lastExportMessage: String?
    /// The last file loaded, until "Go Back".
    public private(set) var loaded: LoadedRules?
    private var beforeLoad: Data?
    /// What there was before the restore whose result shows. Kept apart from a loaded file's way back.
    private var beforeRestore: Data?
    public var mayGoBack: Bool { beforeRestore != nil }
    /// The restore that was made has been taken back.
    public private(set) var wentBack = false
    private var afterLoad: Contents?
    private var copied: Contents?
    /// Set when "Go Back" would lose changes made since the load: where the copy of them is. Cleared by the answer.
    public private(set) var goBackCopyPath: String?
    private let store: RuleStore
    private let authorizer: any AdminAuthorizing
    public var vault: any BackupVaulting
    private var reviewedRevision: UInt64 = 0
    private let clock: any WallClock

    public init(
        store: RuleStore, authorizer: any AdminAuthorizing = SystemAdminAuthorizer(), vault: any BackupVaulting, clock: any WallClock = SystemClock()
    ) {
        self.store = store
        self.authorizer = authorizer
        self.vault = vault
        self.clock = clock
    }

    // MARK: export

    func globalDefaults() -> [String: JSONValue] {
        // The vendor's `globalDefaults` is a settings object. Ours is carried under one key, which our own import reads back.
        guard let data = try? JSONEncoder().encode(store.settings), let value = try? JSONValue(parsing: data) else { return [:] }
        return ["openconnection-settings": value]
    }
    /// `lossless` adds the `x-openconnection*` keys so a restore into OpenConnection loses nothing.
    public func exportBackup(lossless: Bool) throws -> LSBackupExportResult {
        try store.repository.requireCompleteForBackup()
        let options = LSBackupExportOptions(
            exportDate: clock.now(), includeCloneExtensions: lossless, additionalUserIDs: [getuid()], globalDefaults: globalDefaults())
        let result = try LSBackup.export(store.configuration, options: options)
        lastExportMessage =
            tr("%lld / %lld rules are in the file.", result.report.carriedRuleCount, result.report.sourceRuleCount)
            + (result.report.hasLoss ? " " + tr("Some information cannot be stored in this format.") : "")
        return result
    }

    // MARK: rules and settings

    /// What the person would lose by going back. How often a rule was used, or a list looked for news, is not theirs.
    private struct Contents: Equatable {
        let rules: RuleList
        let groups: [RuleGroup]
        /// The rest of the policy (the mode, the filter switch, the local network), written out: `Policy` cannot be compared.
        let choices: Data?
        let profiles: [Profile]
        let ruleMetadata: [String: RuleMetadata]
        let groupMetadata: [String: GroupMetadata]
        let activeProfileID: String?
        let settings: AppSettings

        init(_ state: PersistedState) {
            var rest = state.configuration.policy
            rules = rest.rules
            groups = rest.groups ?? []
            rest.rules = []
            rest.groups = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            choices = try? encoder.encode(rest)
            profiles = state.configuration.profiles
            ruleMetadata = state.ruleMetadata.mapValues {
                var metadata = $0
                metadata.useCount = 0
                metadata.lastUsedAt = nil
                return metadata
            }
            groupMetadata = state.groupMetadata.mapValues {
                var metadata = $0
                metadata.lastChecked = nil
                metadata.lastError = nil
                return metadata
            }
            activeProfileID = state.activeProfileID
            settings = state.settings
        }
    }
    private var contents: Contents { Contents(store.repository.snapshot()) }

    /// Keeps a copy of rules and settings as they are now.
    private func keepCopy() throws -> URL {
        let current = try exportBackup(lossless: true)
        return try vault.saveCopy(lsbackup: current.data, appState: try store.exportBackup(), now: clock.now())
    }

    /// Replaces rules and settings with the file's. A copy of what is there is kept first, and nothing changes when that cannot be made.
    public func loadRules(_ data: Data, name: String) throws {
        let state = try store.repository.compactBackup()
        _ = try keepCopy()
        let before = store.settings
        let count = store.rules.count
        try store.repository.importBackup(data, chosenFile: true)
        beforeLoad = state
        afterLoad = contents
        goBackCopyPath = nil
        loaded = LoadedRules(
            fileName: name, rulesBefore: count, rulesAfter: store.rules.count, changedProtection: !before.protectedChanges(to: store.settings).isEmpty)
    }
    /// Takes the last load back, after keeping a copy of what is there. When rules or settings changed since the load, nothing is
    /// replaced yet: `goBackCopyPath` asks, and `confirmGoBack` or `keepChanges` answers.
    public func goBack() throws {
        guard beforeLoad != nil else { return }
        try store.repository.guardEditing()
        let path = try keepCopy().path
        copied = contents
        if copied == afterLoad { try restore() } else { goBackCopyPath = path }
    }
    /// Goes back although later changes are lost.
    public func confirmGoBack() throws {
        if contents != copied { _ = try keepCopy() }
        try restore()
    }
    public func keepChanges() { goBackCopyPath = nil }
    private func restore() throws {
        guard let beforeLoad else { return }
        try store.repository.importBackup(beforeLoad)
        self.beforeLoad = nil
        afterLoad = nil
        copied = nil
        goBackCopyPath = nil
        loaded = nil
    }

    // MARK: restore wizard

    public func reset() {
        page = .chooseFile
        fileName = nil
        preview = nil
        outcome = nil
        error = nil
        busy = false
        beforeRestore = nil
        wentBack = false
        clearSettingChanges()
    }
    private func clearSettingChanges() {
        settingChanges = []
        otherSettingsChange = false
        applyProtectedSettings = false
    }
    /// Compares the file's settings with the current ones, so the review page can show what a restore would change.
    private func compareSettings(of result: LSBackupImportResult) {
        clearSettingChanges()
        guard let carried = store.carriedSettings(in: result) else { return }
        let current = store.settings
        settingChanges = current.protectedChanges(to: carried)
        otherSettingsChange = current.taking(carried, protectedToo: false) != current
    }

    /// Reads and checks the file. Nothing changes until the user confirms on the review page.
    public func choose(data: Data, name: String) {
        error = nil
        guard data.count <= LSBackup.maximumBytes else {
            error = BackupError.tooLarge.description
            return
        }
        switch LSBackup.sniff(data) {
        case .json: break
        case .replicatedLog:
            error = BackupError.notJSON(tr("replicated log (.xpl)")).description
            return
        case .legacy:
            error = BackupError.notJSON(tr("legacy")).description
            return
        case .unknown:
            error = BackupError.unreadable(tr("unknown format")).description
            return
        }
        do {
            let imported = try LSBackup.import(data, options: LSBackupImportOptions(now: clock.now()))
            preview = imported
            compareSettings(of: imported)
            fileName = name
            reviewedRevision = store.knownRevision
            page = .review
        } catch { self.error = BackupError.unreadable(errorText(error)).description }
    }
    public func choose(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            error = BackupError.unreadable(tr("cannot read the file")).description
            return
        }
        choose(data: data, name: url.lastPathComponent)
    }
    public func back() {
        if page == .review && !busy {
            page = .chooseFile
            preview = nil
            error = nil
            clearSettingChanges()
        }
    }

    public var loss: [LSBackupFinding] { preview?.report.lossFindings ?? [] }
    public var notes: [LSBackupFinding] { (preview?.report.findings ?? []).filter { !$0.isLoss } }

    /// Authorizes, keeps a copy of what is there, then replaces the configuration through the same revision-checked path an
    /// edit takes. The copy comes first, so a failed restore leaves a way back.
    public func performImport() async {
        guard let preview, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        if store.isRemote, store.knownRevision != reviewedRevision {
            error = BackupError.changedSinceReview.description
            page = .chooseFile
            return
        }
        guard await authorizer.authorize(reason: tr("OpenConnection wants to replace the rules, profiles and settings of every user of this Mac."))
        else {
            error = BackupError.notAuthorized.description
            return
        }
        var copyPath: String?
        let before: Data
        do {
            let current = try exportBackup(lossless: true)
            let state = try store.exportBackup()
            before = state
            copyPath = try vault.saveCopy(lsbackup: current.data, appState: state, now: clock.now()).path
        } catch {
            self.error = tr("A copy of the current configuration could not be made, so nothing was restored. (%@)", errorText(error))
            return
        }
        do {
            try store.restoreBackup(preview, applyProtectedSettings: applyProtectedSettings)
            await store.flushRemote()
            if store.lastChangeFailed { throw BackupError.refused(store.syncMessage ?? tr("The service did not accept the configuration.")) }
            outcome = BackupOutcome(success: true, message: tr("The configuration was imported successfully."), copyPath: copyPath)
            beforeRestore = before
        } catch {
            outcome = BackupOutcome(success: false, message: errorText(error), copyPath: copyPath)
        }
        page = .finished
    }

    /// Puts back what there was before the restore, after keeping a copy of what is there now, so that nothing is lost either way.
    public func goBackFromRestore() async {
        guard let beforeRestore, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try store.repository.guardEditing()
            let copy = try keepCopy().path
            try store.repository.importBackup(beforeRestore)
            await store.flushRemote()
            if store.lastChangeFailed { throw BackupError.refused(store.syncMessage ?? tr("The service did not accept the configuration.")) }
            self.beforeRestore = nil
            wentBack = true
            outcome = BackupOutcome(success: true, message: tr("The configuration from before the restore is back."), copyPath: copy)
        } catch { self.error = errorText(error) }
    }
}

extension RuleRepository {
    /// The settings object a backup carries, nil when it has none or it does not decode.
    func carriedSettings(in result: LSBackupImportResult) -> AppSettings? {
        guard let object = result.globalDefaults["openconnection-settings"] else { return nil }
        return try? JSONDecoder().decode(AppSettings.self, from: object.jsonData)
    }
    /// Replaces rules, groups and profiles with a backup's. Our own settings object travels in `globalDefaults`; vendor keys are not read.
    /// The file's settings are taken except the protected switches (the filter, the kill switch, Apple programs, `security`), which
    /// stay as they are unless `applyProtectedSettings` says the user agreed on the review page.
    public func restoreBackup(_ result: LSBackupImportResult, applyProtectedSettings: Bool = false) throws {
        try guardEditing()
        try requireCompleteForReplacement()
        let before = settings
        try commit(keepingOnlineLists(in: result.configuration.policy), profiles: result.configuration.profiles)
        let now = self.now
        ruleMetadata = Dictionary(uniqueKeysWithValues: ordinaryRules.map { ($0.id, RuleMetadata(createdAt: now)) })
        var names: [String: GroupMetadata] = [:]
        for g in policy.groups ?? [] {
            var meta = GroupMetadata(name: g.name ?? g.id, details: g.descriptionText ?? "", kind: g.isBlocklist ? .imported : .local)
            // Where a list comes from is in no backup, so what is known here stays. A list the backup lacks has its name only here.
            if let held = groupMetadata[g.id], held.subscriptionURL != nil {
                if g.name == nil { meta.name = held.name }
                (meta.kind, meta.subscriptionURL) = (held.kind, held.subscriptionURL)
            }
            names[g.id] = meta
        }
        groupMetadata = names
        if let carried = carriedSettings(in: result) {
            settings = before.taking(carried, protectedToo: applyProtectedSettings)
        } else {
            settings = before
        }
        if let active = activeProfileID, !profiles.contains(where: { $0.id == active }) { activeProfileID = nil }
        emit([.replaceConfiguration(configuration)])
        persist()
    }
    /// The service goes on updating an online list whatever a restore brings, and would make its group again days later, without its name.
    /// So a list the backup does not have stays, where the person can see it and remove it.
    private func keepingOnlineLists(in restored: Policy) -> Policy {
        let known = Set((restored.groups ?? []).map(\.id))
        let lists = isRemote ? groups.filter { !known.contains($0.id) && groupMetadata[$0.id]?.subscriptionURL != nil } : []
        guard !lists.isEmpty else { return restored }
        var result = restored
        result.groups = (restored.groups ?? []) + lists
        let kept = Set(lists.map(\.id))
        result.rules.append(contentsOf: policy.rules.filter { $0.groupID.map(kept.contains) == true })
        return result
    }
}
