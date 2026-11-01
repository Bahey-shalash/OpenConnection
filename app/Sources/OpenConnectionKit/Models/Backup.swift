import Clocks
import FileSystemPort
import Foundation
import Observation
import Security
import PolicyCore
import PolicyWire

/// Asks the system for administrator authority before a restore, as the product we study does. The real one shows the
/// system's own password sheet; tests answer directly.
public protocol AdminAuthorizing: Sendable {
    func authorize(reason: String) async -> Bool
}
/// Uses Authorization Services with the administrator right. The prompt text is ours.
public struct SystemAdminAuthorizer: AdminAuthorizing {
    public init() {}
    public func authorize(reason: String) async -> Bool {
        await Task.detached { () -> Bool in
            var ref: AuthorizationRef?
            guard AuthorizationCreate(nil, nil, [], &ref) == errAuthorizationSuccess, let ref else { return false }
            defer { AuthorizationFree(ref, [.destroyRights]) }
            return kAuthorizationRightExecute.withCString { rightName in
                kAuthorizationEnvironmentPrompt.withCString { promptName in
                    reason.withCString { text -> Bool in
                        var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                        return withUnsafeMutablePointer(to: &item) { itemPointer -> Bool in
                            var rights = AuthorizationRights(count: 1, items: itemPointer)
                            var promptItem = AuthorizationItem(
                                name: promptName, valueLength: strlen(text), value: UnsafeMutableRawPointer(mutating: text), flags: 0)
                            return withUnsafeMutablePointer(to: &promptItem) { promptPointer -> Bool in
                                var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                                return AuthorizationCopyRights(ref, &rights, &environment, [.interactionAllowed, .extendRights, .preAuthorize], nil)
                                    == errAuthorizationSuccess
                            }
                        }
                    }
                }
            }
        }.value
    }
}
/// For tests and for runs where the service itself is the authority.
public struct FixedAuthorizer: AdminAuthorizing {
    public let answer: Bool
    public init(_ answer: Bool) { self.answer = answer }
    public func authorize(reason: String) async -> Bool { answer }
}

/// Keeps a copy of the current configuration before a restore replaces it, newest eight.
public protocol BackupVaulting: Sendable {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL
    func copies() -> [URL]
}
public struct DirectoryBackupVault: BackupVaulting {
    public let directory: URL
    public let keep: Int
    private let fileSystem: any FileSystem
    public init(directory: URL, keep: Int = 8, fileSystem: any FileSystem = LiveFileSystem()) {
        self.directory = directory
        self.keep = keep
        self.fileSystem = fileSystem
    }
    private static func stamp(_ now: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        return f.string(from: now)
    }
    public func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL {
        try fileSystem.createDirectory(directory, mode: 0o700)
        var base = "before-restore-" + Self.stamp(now)
        var n = 1
        while fileSystem.exists(directory.appendingPathComponent(base + ".lsbackup")) {
            n += 1
            base = "before-restore-" + Self.stamp(now) + "-\(n)"
        }
        let main = directory.appendingPathComponent(base + ".lsbackup")
        try fileSystem.replace(main, with: lsbackup, mode: 0o600, durable: false)
        let state = directory.appendingPathComponent(base + ".app-state.json")
        try fileSystem.replace(state, with: appState, mode: 0o600, durable: false)
        for suffix in [".lsbackup", ".app-state.json"] {
            let old = copiesWithSuffix(suffix)
            for url in old.dropFirst(keep) { try? fileSystem.remove(url) }
        }
        return main
    }
    private func copiesWithSuffix(_ suffix: String) -> [URL] {
        let all = (try? fileSystem.list(directory)) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("before-restore-") && $0.lastPathComponent.hasSuffix(suffix) }.sorted {
            $0.lastPathComponent > $1.lastPathComponent
        }
    }
    public func copies() -> [URL] { copiesWithSuffix(".lsbackup") }
}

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
    /// The switches that weaken or turn off a protection: the filter, the kill switch, Apple programs, every `security` switch and the
    /// recording of the connection history, which decides what about you is written to disk.
    static var protectedSwitches: [(id: String, title: String, path: WritableKeyPath<AppSettings, Bool>)] {
        [
            ("general.filterEnabled", "Network filter", \.general.filterEnabled),
            ("general.blockAllTraffic", "Block All Traffic", \.general.blockAllTraffic),
            ("general.allowApplePrograms", "Allow Apple programs automatically", \.general.allowApplePrograms),
            ("security.allowRuleEditing", "Allow rule editing", \.security.allowRuleEditing),
            ("security.allowProfileSwitching", "Allow profile switching", \.security.allowProfileSwitching),
            ("security.allowSettingsEditing", "Allow settings editing", \.security.allowSettingsEditing),
            ("security.allowGlobalRuleEditing", "Allow global rule editing", \.security.allowGlobalRuleEditing),
            ("security.allowTerminalAccess", "Allow access via Terminal", \.security.allowTerminalAccess),
            ("security.allowGUIScripting", "Allow GUI scripting access", \.security.allowGUIScripting),
            ("security.hideConnectionsFromOtherUsers", "Hide my connections from other users", \.security.hideConnectionsFromOtherUsers),
            ("security.verifyAssertedNames", "Verify server names asserted by processes", \.security.verifyAssertedNames),
            ("security.filterVerification", "Verify the filter against the service's decisions", \.security.filterVerification),
            ("monitor.recordHistory", "Record connection history", \.monitor.recordHistory)
        ]
    }
    /// These settings with the protected switches, and the choice of what the filter does without a decision, taken from `current`.
    func keepingProtectedSwitches(of current: AppSettings) -> AppSettings {
        var result = self
        for item in Self.protectedSwitches { result[keyPath: item.path] = current[keyPath: item.path] }
        result.general.filterFailMode = current.general.filterFailMode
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
        return changes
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
    public private(set) var lastExport: LSBackupReport?
    public private(set) var lastExportMessage: String?
    private let store: RuleStore
    private let authorizer: any AdminAuthorizing
    public var vault: any BackupVaulting
    private var fileData: Data?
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
        if !store.partialBlocklists.isEmpty {
            throw BackupError.refused(tr("The service sent only part of its blocklists, so a complete backup cannot be made from here."))
        }
        let options = LSBackupExportOptions(
            exportDate: clock.now(), includeCloneExtensions: lossless, additionalUserIDs: [getuid()], globalDefaults: globalDefaults())
        let result = try LSBackup.export(store.configuration, options: options)
        lastExport = result.report
        lastExportMessage =
            tr("%lld / %lld rules are in the file.", result.report.carriedRuleCount, result.report.sourceRuleCount)
            + (result.report.hasLoss ? " " + tr("Some information cannot be stored in this format.") : "")
        return result
    }

    // MARK: restore wizard

    public func reset() {
        page = .chooseFile
        fileName = nil
        preview = nil
        fileData = nil
        outcome = nil
        error = nil
        busy = false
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
        otherSettingsChange = carried.keepingProtectedSwitches(of: current) != current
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
            fileData = data
            fileName = name
            reviewedRevision = store.knownRevision
            page = .review
        } catch { self.error = BackupError.unreadable(String(describing: error)).description }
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
        if page == .review {
            page = .chooseFile
            preview = nil
            fileData = nil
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
        do {
            let current = try exportBackup(lossless: true)
            let state = try store.exportBackup()
            copyPath = try vault.saveCopy(lsbackup: current.data, appState: state, now: clock.now()).path
        } catch {
            self.error = tr("A copy of the current configuration could not be made, so nothing was restored. (%@)", String(describing: error))
            return
        }
        do {
            try store.restoreBackup(preview, applyProtectedSettings: applyProtectedSettings)
            await store.flushRemote()
            if store.lastChangeFailed { throw BackupError.refused(store.syncMessage ?? tr("The service did not accept the configuration.")) }
            outcome = BackupOutcome(success: true, message: tr("The configuration was imported successfully."), copyPath: copyPath)
        } catch {
            outcome = BackupOutcome(success: false, message: String(describing: error), copyPath: copyPath)
        }
        page = .finished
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
        try commit(result.configuration.policy, profiles: result.configuration.profiles)
        let now = self.now
        ruleMetadata = Dictionary(uniqueKeysWithValues: policy.rules.map { ($0.id, RuleMetadata(createdAt: now)) })
        var names: [String: GroupMetadata] = [:]
        for g in policy.groups ?? [] {
            names[g.id] = GroupMetadata(name: g.name ?? g.id, details: g.descriptionText ?? "", kind: g.isBlocklist ? .imported : .local)
        }
        groupMetadata = names
        if let carried = carriedSettings(in: result) {
            settings = applyProtectedSettings ? carried : carried.keepingProtectedSwitches(of: before)
        } else {
            settings = before
        }
        if let active = activeProfileID, !profiles.contains(where: { $0.id == active }) { activeProfileID = nil }
        emit([.replaceConfiguration(configuration)])
        persist()
    }
}
