import Foundation
import PolicyCore

/// What the person can let programs other than the app do, while "Allow access via Terminal" or "Allow GUI scripting" is on: the parts of
/// the automation mode. Everything is off until it is switched on in the app, and it always ends by itself (`programAccessUntil`).
/// What is in no permission stays with the app alone (`OriginCheck.app`): answering prompts above all.
public enum ProgramAccess: String, Codable, CaseIterable, Sendable {
    /// Read what the caller's programs connected to: the history, the traffic, the DNS log and the rule usage.
    case readHistory
    /// Add, change and delete rules, groups and lists, and switch the profile, as long as the change opens nothing as a whole
    /// (`reduceProtection`). A rule can settle a waiting prompt.
    case changeRules
    /// Change the settings, the operation mode and the profiles; erase the history; change the log levels.
    case changeSettings
    /// Make the firewall let more through as a whole: switch the filter or the blocking of names off, leave "Block All", let connections
    /// pass when the service does not answer, let Apple's programs through, count more addresses as the local network, choose who answers
    /// lookups, open rules or profiles to users who are not administrators, go to a more open mode, by itself, with a profile or by a switch
    /// the network brings, allow every program more than a single server, or subscribe to rules from elsewhere. Needed on top of
    /// `changeRules` or `changeSettings`.
    case reduceProtection
}

extension ServiceSettings {
    /// What a client of this origin may do at `time` beyond what every client may. The app holds everything; no other client holds
    /// anything without an end that lies ahead.
    public func programAccess(of origin: ClientOrigin, at time: Date) -> Set<ProgramAccess> {
        let on =
            switch origin {
            case .direct: true
            case .terminal: allowTerminalAccess
            case .guiScripting: allowGUIScripting
            }
        guard on else { return [] }
        if origin == .direct { return Set(ProgramAccess.allCases) }
        guard let programAccessUntil, time.timeIntervalSince1970 < Double(programAccessUntil) else { return [] }
        return programAccess
    }

    /// Whether these settings give programs anything that `current` does not: a switch, a permission, more time or the Allow button. Only the app may save
    /// such a change, whatever a program was permitted, so none can extend its own reach.
    public func opensProgramAccess(beyond current: ServiceSettings) -> Bool {
        (allowTerminalAccess && !current.allowTerminalAccess) || (allowGUIScripting && !current.allowGUIScripting)
            || !programAccess.isSubset(of: current.programAccess) || (programAccessUntil ?? 0) > (current.programAccessUntil ?? 0)
            || (allowProgramAnswers && !current.allowProgramAnswers)
    }

    /// Whether these settings have the app answer questions with Allow by itself where `current` does not, or in another way than now. It
    /// would be the program's own answer, so only the app may save such a change.
    public func answersMoreQuestions(than current: ServiceSettings) -> Bool { automaticAllow != nil && automaticAllow != current.automaticAllow }

    /// Whether these settings bring rules under Suggestions that `current` does not have there. One click of the owner stores such a rule with the
    /// owner's rights, so only the app may put it there.
    public func plantsSuggestions(beyond current: ServiceSettings) -> Bool { suggestedRules != nil && suggestedRules != current.suggestedRules }

    /// Whether these settings show administrators the connections of other people where `current` hides them. Reading the history is for what the
    /// caller's own programs connected to, so only the app may lift this.
    public func showsOtherUsers(beyond current: ServiceSettings) -> Bool { !hideConnectionsFromOtherUsers && current.hideConnectionsFromOtherUsers }

    /// Whether these settings let connections or names through that `current` stops. Who answers the lookups counts too: a rule for a site
    /// holds for the addresses its name leads to. What automatic switching can lead to depends on the profiles (`ProtectionState`).
    public func reducesProtection(of current: ServiceSettings) -> Bool {
        (current.filterEnabled && !filterEnabled) || prolongsPause(of: current) || (current.dnsBlocking && !dnsBlocking)
            || (current.blockAllTraffic && !blockAllTraffic) || filterFailMode.strictness < current.filterFailMode.strictness
            || (allowApplePrograms && !current.allowApplePrograms) || (current.filterDamagedStateDefault == .block && filterDamagedStateDefault != .block)
            || !Set(additionalLocalRanges).isSubset(of: current.additionalLocalRanges) || dnsProxy != current.dnsProxy || dnsChoices != current.dnsChoices
            || (allowGlobalRuleEditing && !current.allowGlobalRuleEditing) || (allowProfileSwitching && !current.allowProfileSwitching)
    }

    /// Whether the filter, off in both, would come on later than in `current`, or never.
    private func prolongsPause(of current: ServiceSettings) -> Bool {
        guard !filterEnabled, !current.filterEnabled, let end = current.filterResumesAt else { return false }
        return filterResumesAt.map { $0 > end } ?? true
    }
}

extension FilterFailMode {
    fileprivate var strictness: Int {
        switch self {
        case .allow, .unknown: 0
        case .denyOnOverload: 1
        case .denyAll: 2
        }
    }
}

extension ConfigurationOperation {
    /// What a program other than the app needs for this operation.
    public var programAccess: Set<ProgramAccess> {
        switch self {
        case .upsertRule, .deleteRule, .setRuleEnabled, .upsertGroup, .deleteGroup, .replaceNameList, .setActiveProfile: [.changeRules]
        case .deleteProfile: [.changeSettings]
        case .upsertProfile(let profile): profile.mode == .silentAllow ? [.changeSettings, .reduceProtection] : [.changeSettings]
        case .setOperationMode(let mode): mode == .silentAllow ? [.changeSettings, .reduceProtection] : [.changeSettings]
        // It can hold anything: rules, modes, and a policy that is switched off.
        case .replaceConfiguration: [.changeRules, .changeSettings, .reduceProtection]
        }
    }
    /// The operation's name in the access record.
    var name: String {
        switch self {
        case .upsertRule: "upsertRule"
        case .deleteRule: "deleteRule"
        case .setRuleEnabled: "setRuleEnabled"
        case .upsertGroup: "upsertGroup"
        case .deleteGroup: "deleteGroup"
        case .replaceNameList: "replaceNameList"
        case .upsertProfile: "upsertProfile"
        case .deleteProfile: "deleteProfile"
        case .setOperationMode: "setOperationMode"
        case .setActiveProfile: "setActiveProfile"
        case .replaceConfiguration: "replaceConfiguration"
        }
    }
}

extension ConfigurationChange {
    /// The kinds of operation in the change, each once, in order of name.
    public var operationNames: [String] { Set(operations.map(\.name)).sorted() }
}

/// One line of the service's record of what programs other than the app did or tried, and of when the app let them (`permitted`).
public struct ProgramAccessEntry: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case done
        /// It was not permitted, so nothing happened.
        case refused
        /// It was permitted and did not work, for example because the configuration had changed.
        case failed
    }
    /// What the app switched on or off for programs.
    public struct Permission: Codable, Equatable, Sendable {
        public var terminal: Bool
        public var scripting: Bool
        /// `ProgramAccess` values.
        public var access: [String]
        /// Seconds since 1970.
        public var until: Int64?
        public init(_ settings: ServiceSettings) {
            terminal = settings.allowTerminalAccess
            scripting = settings.allowGUIScripting
            access = settings.programAccess.map(\.rawValue).sorted()
            until = settings.programAccessUntil
        }
    }
    /// The first and the last time, in seconds since 1970, and how often in between: the same call again soon is one line.
    public var time: Int64
    public var lastTime: Int64
    public var count: Int
    public var userID: UInt32
    public var origin: ClientOrigin
    /// `AgentOperation` value.
    public var operation: String
    /// The kinds of change in an `updateConfiguration`.
    public var changes: [String]?
    public var outcome: Outcome
    public var permitted: Permission?
    public init(
        time: Int64, userID: UInt32, origin: ClientOrigin, operation: AgentOperation, changes: [String]? = nil, outcome: Outcome,
        permitted: Permission? = nil
    ) {
        self.time = time
        lastTime = time
        count = 1
        self.userID = userID
        self.origin = origin
        self.operation = operation.rawValue
        self.changes = changes
        self.outcome = outcome
        self.permitted = permitted
    }
    /// Whether `other` is the same thing at another time.
    public func repeats(_ other: ProgramAccessEntry) -> Bool {
        userID == other.userID && origin == other.origin && operation == other.operation && changes == other.changes && outcome == other.outcome
            && permitted == other.permitted
    }
}
