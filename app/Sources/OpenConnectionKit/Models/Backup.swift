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
    /// Whose rules the file held, when some are not of the person's own user number.
    public var ownerNotes: [String] = []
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
    private var afterLoad: BackupContents?
    private var copied: BackupContents?
    /// The load that "Go Back" took back, until the service has answered.
    private var takenBack: (loaded: LoadedRules?, beforeLoad: Data, afterLoad: BackupContents?)?
    /// Set when "Go Back" would lose changes made since the load: where the copy of them is. Cleared by the answer.
    public private(set) var goBackCopyPath: String?
    private let store: RuleStore
    private let authorizer: any AdminAuthorizing
    public var vault: any BackupVaulting
    private var reviewedRevision: UInt64 = 0
    private let clock: any WallClock

    /// What the review page says about rules of other user numbers.
    public private(set) var ownerNotes: [String] = []
    /// A file of another account of this Mac: its rules become the person's only when they say so on the review page.
    public var mayTakeOver: Bool { offeredOwner != nil }
    public var takesOver = false
    private var offeredOwner: UInt32?
    private let hasAccount: (UInt32) -> Bool
    public init(
        store: RuleStore, authorizer: any AdminAuthorizing = SystemAdminAuthorizer(), vault: any BackupVaulting, clock: any WallClock = SystemClock(),
        hasAccount: @escaping (UInt32) -> Bool = { getpwuid($0) != nil }
    ) {
        self.hasAccount = hasAccount
        self.store = store
        self.authorizer = authorizer
        self.vault = vault
        self.clock = clock
    }

    // MARK: export

    func globalDefaults() -> [String: JSONValue] {
        // `globalDefaults` in Little Snitch's backup format is a settings object. Ours is carried under keys of its own, which our own import reads back.
        func value(_ object: some Encodable) -> JSONValue? { (try? JSONEncoder().encode(object)).flatMap { try? JSONValue(parsing: $0) } }
        var defaults: [String: JSONValue] = [:]
        defaults["openconnection-settings"] = value(store.settings)
        let lists = store.repository.shippedListsToCarry
        if !lists.isEmpty { defaults[RuleRepository.shippedListsKey] = value(lists) }
        return defaults
    }
    /// `lossless` adds the `x-openconnection*` keys so a restore into OpenConnection loses nothing.
    public func exportBackup(lossless: Bool) throws -> LSBackupExportResult {
        try store.repository.requireCompleteForBackup()
        let options = LSBackupExportOptions(
            exportDate: clock.now(), includeCloneExtensions: lossless, additionalUserIDs: [getuid()], globalDefaults: globalDefaults())
        var configuration = store.configuration
        configuration.policy.groups = configuration.policy.groups?.map(store.repository.named)
        // What was approved is noted beside the rules, and the file has a place for it in each rule.
        configuration.policy.rules = configuration.policy.rules.mapIndividual { rule in
            var rule = rule
            rule.isApproved = store.repository.metadata(for: rule.id).approved ? nil : false
            return rule
        }
        let result = try LSBackup.export(configuration, options: options)
        lastExportMessage =
            tr("%lld / %lld rules are in the file.", result.report.carriedRuleCount, result.report.sourceRuleCount)
            + (result.report.hasLoss ? " " + tr("Some information cannot be stored in this format.") : "")
        return result
    }

    // MARK: rules and settings

    private var contents: BackupContents { BackupContents(store.repository.snapshot()) }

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
        let count = store.rules.shownCount
        let notes = try store.repository.importBackup(data, chosenFile: true, hasAccount: hasAccount)
        beforeLoad = state
        afterLoad = contents
        goBackCopyPath = nil
        loaded = LoadedRules(
            fileName: name, rulesBefore: count, rulesAfter: store.rules.shownCount, changedProtection: !before.protectedChanges(to: store.settings).isEmpty,
            ownerNotes: notes)
    }
    /// The service can still refuse what was loaded. It then shows what it holds again, and the page must not say that the file is in.
    public func confirmLoaded() async throws {
        guard let refusal = await refusal() else { return }
        (loaded, beforeLoad, afterLoad) = (nil, nil, nil)
        throw refusal
    }
    /// The service can refuse the way back as well. What was loaded is then still in force, and "Go Back" is there for another try.
    public func confirmWentBack() async throws {
        let refusal = await refusal()
        defer { takenBack = nil }
        guard let refusal else { return }
        if loaded == nil, let takenBack { (loaded, beforeLoad, afterLoad) = takenBack }
        throw refusal
    }
    /// Why the service did not take the last change, or nil.
    private func refusal() async -> BackupError? {
        await store.flushRemote()
        // Edits still waiting to be taken back were refused, whatever a later change was answered.
        guard store.lastChangeFailed || !store.mirror.refusedEdits.isEmpty else { return nil }
        return .refused(store.syncMessage ?? tr("The service did not accept the configuration."))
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
        takenBack = (loaded, beforeLoad, afterLoad)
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
        ownerNotes = []
        (offeredOwner, takesOver) = (nil, false)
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
            var imported = try LSBackup.import(data, options: LSBackupImportOptions(now: clock.now()))
            let me = getuid()
            // The file lists the user it was made by. When this person is not among its users, it comes from another account.
            let users = imported.users.compactMap { user in UInt32(exactly: user.uid).map { ($0, user.ruleCount) } }
            let counts = Dictionary(users, uniquingKeysWith: +)
            let owners = FileOwners(ruleCounts: counts, me: me) { [hasAccount] in counts[me] == nil && !hasAccount($0) }
            owners.adopt(&imported.configuration.policy.rules, as: me)
            preview = imported
            compareSettings(of: imported)
            ownerNotes = owners.notes
            offeredOwner = counts[me] == nil ? owners.candidate : nil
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
    /// Rules of the file that nobody has approved yet. They stay new. Entries of a blocklist do not: what is known about each is not saved.
    public var newRules: Int {
        guard let policy = preview?.configuration.policy else { return 0 }
        let lists = Set((policy.groups ?? []).filter(\.isBlocklist).map(\.id))
        return policy.rules.individual.count { $0.isApproved == false && $0.groupID.map(lists.contains) != true && !policy.rules.isSecond($0.id) }
    }
    /// What the review page says about a file of another version of the format.
    var versionNote: String? {
        guard let mismatch = preview?.report.versionMismatch else { return nil }
        guard let found = mismatch.found else { return tr("The file does not say which version it comes from. It is still read.") }
        return tr(
            "The file comes from another version than OpenConnection knows (%@ instead of %@). It is still read.", String(found), String(mismatch.expected))
    }
    public var notes: [LSBackupFinding] { (preview?.report.findings ?? []).filter { !$0.isLoss } }

    /// Authorizes, keeps a copy of what is there, then replaces the configuration through the same revision-checked path an
    /// edit takes. The copy comes first, so a failed restore leaves a way back.
    public func performImport() async {
        guard var preview, !busy else { return }
        if takesOver, let offeredOwner { FileOwners.move(&preview.configuration.policy.rules, from: offeredOwner, to: getuid()) }
        busy = true
        error = nil
        defer { busy = false }
        if store.isRemote, store.knownRevision != reviewedRevision {
            error = BackupError.changedSinceReview.description
            page = .chooseFile
            return
        }
        // Refused before the system asks for the password, not after.
        guard !store.editingLocked else { return error = errorText(StoreError.locked) }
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

/// What the person would lose by going back. How often a rule was used, or a list looked for news, is not theirs.
private struct BackupContents: Equatable {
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

extension LSBackupImportResult {
    /// What the file brings, counted. In the file a blocklist is a group too, for a person it is none.
    var contents: String {
        let groups = configuration.policy.groups ?? []
        let lists = groups.count(where: \.isBlocklist)
        return tr(
            "%lld of %lld rules can be restored. Profiles: %lld. Rule groups: %lld. Blocklists: %lld.", report.carriedRuleCount, report.sourceRuleCount,
            configuration.profiles.count, groups.count - lists, lists)
    }
}
