import FileSystemPort
import Foundation
import PolicyCore
import PolicyWire
import Security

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

/// Keeps a copy of the current configuration before a restore replaces it: the newest eight, or fewer when long lists make them large.
public protocol BackupVaulting: Sendable {
    func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL
    func copies() -> [URL]
}
public struct DirectoryBackupVault: BackupVaulting {
    public let directory: URL
    public let keep: Int
    /// The newest two copies are kept whatever they take, older ones only as long as all together stay below this. One copy of 150,000 names
    /// is 60 MB.
    let mostBytes: Int
    private static let endings = [".lsbackup", ".app-state.json"]
    private let fileSystem: any FileSystem
    public init(directory: URL, keep: Int = 8, mostBytes: Int = 150_000_000, fileSystem: any FileSystem = LiveFileSystem()) {
        self.directory = directory
        self.keep = keep
        self.mostBytes = mostBytes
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
        removeOldCopies(justMade: Self.name(of: main))
        return main
    }
    /// A copy's two files share the name before their ending.
    private static func name(of url: URL) -> String {
        endings.reduce(url.lastPathComponent) { $0.hasSuffix($1) ? String($0.dropLast($1.count)) : $0 }
    }
    /// Newest first by when the file was written. The names say the local time, which goes back in autumn and on a flight west.
    private func newestFirst(_ names: [String]) -> [String] {
        let made = Dictionary(
            uniqueKeysWithValues: names.map { ($0, (try? fileSystem.attributes(directory.appendingPathComponent($0 + ".lsbackup")).modified) ?? .distantPast) })
        return names.sorted { made[$0] != made[$1] ? made[$0]! > made[$1]! : $0 > $1 }
    }
    private func removeOldCopies(justMade: String) {
        let pairs = Dictionary(grouping: kept(), by: Self.name(of:))
        // Whatever the clock says, the copy that was just made stays.
        let order = [justMade] + newestFirst(pairs.keys.filter { $0 != justMade })
        var bytes = 0
        for (index, name) in order.enumerated() {
            let pair = pairs[name] ?? []
            bytes += pair.reduce(0) { $0 + Int((try? fileSystem.attributes($1).size) ?? 0) }
            guard index >= keep || (index >= 2 && bytes > mostBytes) else { continue }
            for url in pair { try? fileSystem.remove(url) }
        }
    }
    private func kept() -> [URL] {
        ((try? fileSystem.list(directory)) ?? []).filter { url in
            url.lastPathComponent.hasPrefix("before-restore-") && Self.endings.contains { url.lastPathComponent.hasSuffix($0) }
        }
    }
    public func copies() -> [URL] {
        let files = kept().filter { $0.lastPathComponent.hasSuffix(".lsbackup") }
        let byName = Dictionary(uniqueKeysWithValues: files.map { (Self.name(of: $0), $0) })
        return newestFirst(Array(byName.keys)).compactMap { byName[$0] }
    }
}

// MARK: - whose rules a file holds

/// A rule holds for the user number it was written for. A file from another account or another Mac may hold the restorer's own rules under a
/// number that is nobody's here, where they would block nothing and nobody would be told.
struct FileOwners {
    /// The number whose rules become those of the person restoring, nil when none does.
    private(set) var moved: UInt32?
    private var movedRules = 0
    /// The one other person of a file that holds nothing of the restorer's, when the number is not taken for an earlier one of theirs.
    private(set) var candidate: UInt32?
    /// Rules of other people, which stay theirs.
    private var otherRules = 0

    /// - Parameters:
    ///   - ruleCounts: the file's rules by user. Numbers below 500 are the system's own.
    ///   - movable: whether the one other person's number may be taken for the restorer's earlier one.
    init(ruleCounts: [UInt32: Int], me: UInt32, movable: (UInt32) -> Bool) {
        let people = ruleCounts.filter { $0.key >= 500 && $0.key <= UInt32(Int32.max) && $0.key != me && $0.value > 0 }
        if ruleCounts[me, default: 0] == 0, people.count == 1, let only = people.first, movable(only.key) {
            (moved, movedRules) = (only.key, only.value)
        } else {
            otherRules = people.values.reduce(0, +)
            if ruleCounts[me, default: 0] == 0, people.count == 1 { candidate = people.keys.first }
        }
    }
    func adopt(_ rules: inout RuleList, as me: UInt32) {
        if let moved { Self.move(&rules, from: moved, to: me) }
    }
    static func move(_ rules: inout RuleList, from other: UInt32, to me: UInt32) {
        rules = rules.mapIndividual { rule in
            var rule = rule
            if rule.userID == other { rule.userID = me }
            return rule
        }
    }
    var notes: [String] {
        var out: [String] = []
        if movedRules > 0 { out.append(tr("Made under another user account. Rules that now apply to you: %lld.", movedRules)) }
        if otherRules > 0 { out.append(tr("Rules that belong to other users and do not apply to you: %lld.", otherRules)) }
        return out
    }
}

// MARK: - what a restore leaves as it is

/// A protected setting whose value in the file differs from the one in force. A file never changes these unless the user agrees.
public struct BackupSettingChange: Identifiable, Equatable, Sendable {
    public let id: String
    /// The settings label (a catalog key).
    public let title: String
    /// The value in force and the file's value, as catalog keys ("On", "Off", or the name of a choice).
    public let current: String
    public let backup: String
    /// Both values the way VoiceOver says them, where the page shows an arrow. Nothing is restored yet, so "now" is the value in force.
    var spoken: String { [tr(title), tr("Now"), tr(current), tr("In the file"), tr(backup)].joined(separator: ", ") }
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
            ("monitor.recordHistory", "Record connection history", \.monitor.recordHistory),
            ("dns.dnsBlocking", SettingsText.blockInDNS, \.dns.dnsBlocking)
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
        if allowsUnanswered != current.allowsUnanswered {
            (result.alert.timeoutEnabled, result.alert.timeoutAction) = (current.alert.timeoutEnabled, current.alert.timeoutAction)
        }
        return result
    }

    /// Whether a question nobody answers is let through. The service too lets no other program switch this on.
    var allowsUnanswered: Bool { alert.timeoutEnabled && alert.timeoutAction == .allow }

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
        if allowsUnanswered != other.allowsUnanswered {
            changes.append(
                BackupSettingChange(
                    id: "alert.timeoutAction", title: "Allow a question nobody answers", current: onOff(allowsUnanswered),
                    backup: onOff(other.allowsUnanswered)))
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
        var incoming = keepingOnlineLists(in: result.configuration.policy, profiles: result.configuration.profiles)
        // Noted beside the rules here, where approving one later is noted too.
        let new = Set(incoming.rules.individual.filter { $0.isApproved == false }.map(\.id))
        incoming.rules = incoming.rules.mapIndividual { rule in
            var rule = rule
            rule.isApproved = nil
            return rule
        }
        let notes = (incoming.groups ?? []).map { ($0.id, described($0, restoring: incoming.rules)) }
        try commit(incoming, profiles: result.configuration.profiles)
        let now = self.now
        ruleMetadata = Dictionary(uniqueKeysWithValues: ordinaryRules.map { ($0.id, RuleMetadata(createdAt: now, approved: !new.contains($0.id))) })
        groupMetadata = Dictionary(uniqueKeysWithValues: notes)
        if let carried = carriedSettings(in: result) {
            settings = before.taking(carried, protectedToo: applyProtectedSettings)
        } else {
            settings = before
        }
        if let active = activeProfileID, !profiles.contains(where: { $0.id == active }) { activeProfileID = nil }
        emit([.replaceConfiguration(configuration)])
        persist()
        onReplaced()
    }
    /// The online lists the service fetches, by group, with their addresses. The command line adds lists without a note of the app's.
    private var onlineLists: [String: String] {
        guard isRemote else { return [:] }
        var lists = groupMetadata.compactMapValues(\.subscriptionURL)
        for info in (link as? ConfigurationMirror)?.status.subscriptions ?? [] { lists[info.descriptor.groupID] = info.descriptor.url }
        return lists
    }
    /// The service goes on updating an online list whatever a restore brings, and would make its group again days later, without its name.
    /// So a list that the file does not have stays, where the person can see it and remove it.
    func keepingOnlineLists(in incoming: Policy, profiles kept: [Profile]) -> Policy {
        let known = Set((incoming.groups ?? []).map(\.id))
        let online = onlineLists
        let lists = groups.filter { !known.contains($0.id) && online[$0.id] != nil }
        guard !lists.isEmpty else { return incoming }
        var result = incoming
        let profileIDs = Set(kept.map(\.id))
        result.groups = (incoming.groups ?? []) + lists.map { Self.limited($0, to: profileIDs) }
        let ids = Set(lists.map(\.id))
        // A rule for a profile that goes could never apply, and the service refuses it.
        let held = policy.rules.filter { $0.groupID.map(ids.contains) == true && $0.profileID.map(profileIDs.contains) != false }
        // A rule moved into the list after the file was saved is also in the file, where it was then. The file's stays.
        let twice = Set(incoming.rules.rules(withIDs: Set(held.map(\.id))).map(\.id))
        result.rules.append(contentsOf: held.filter { !twice.contains($0.id) })
        return result
    }
    /// Without what concerns profiles that are gone. A site allowed only in such a one is allowed nowhere now, not everywhere.
    private static func limited(_ group: RuleGroup, to profiles: Set<String>) -> RuleGroup {
        var result = group
        let exceptions = (group.exceptions ?? []).compactMap { exception -> ListException? in
            var exception = exception
            exception.profiles = exception.profiles?.filter(profiles.contains)
            return exception.profiles?.isEmpty == true ? nil : exception
        }
        result.exceptions = exceptions.isEmpty ? nil : exceptions
        let off = (group.disabledInProfiles ?? []).filter(profiles.contains)
        result.disabledInProfiles = off.isEmpty ? nil : off
        return result
    }
    /// What the app notes beside the rules of a group that a restore brings. A backup holds no more than its name and description.
    func described(_ group: RuleGroup, restoring restored: RuleList? = nil) -> GroupMetadata {
        // A list that came with the app has another identifier on another Mac, and the same name.
        let held =
            groupMetadata[group.id] != nil ? group.id : groupMetadata.first { $0.value.builtInID != nil && $0.value.name == group.name }?.key
        var note = held.flatMap { groupMetadata[$0] } ?? GroupMetadata(name: group.id, kind: group.isBlocklist ? .imported : .local)
        // The next start has to make the restored list match the app's file again, while what the person had removed by then stays removed.
        // Names the file gained since the save go with the restore: forgetting that they were read lets them come again. Names it dropped
        // since come back with it: noting them as read lets them go again. Any other name that comes back is one the person added.
        if let restored, let held, let read = note.shippedNames {
            let back = Set(restored.rules(inGroup: group.id).compactMap { $0.destination?.value })
            let now = Set(rules(inGroup: held).compactMap { $0.destination?.value })
            let lost = now.subtracting(back)
            note.shippedNames = read.filter { !lost.contains($0) } + back.intersection(note.droppedNames ?? []).subtracting(read).sorted()
        }
        if let name = group.name { note.name = name }
        if let details = group.descriptionText { note.details = details }
        // On another Mac nothing tells that this is the person's own list of sites, which "Block for Every App" looks for, but its name and that it
        // came with a description. A list from a file has none.
        if held == nil, group.isBlocklist, note.name == Self.myBlocklistName, !note.details.isEmpty { note.kind = .local }
        if let url = onlineLists[group.id] { (note.kind, note.subscriptionURL) = (.subscribed, url) }
        return note
    }
    /// The group with the name and description the pages show, for a backup: they live beside the rules, not in them.
    func named(_ group: RuleGroup) -> RuleGroup {
        guard let note = groupMetadata[group.id] else { return group }
        var result = group
        result.name = note.name
        if !note.details.isEmpty { result.descriptionText = note.details }
        return result
    }
}
