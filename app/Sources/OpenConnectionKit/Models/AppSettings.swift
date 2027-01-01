import Foundation
import Darwin
import Network
import PolicyCore
import PolicyWire

public enum RateUnit: String, Codable, CaseIterable, Identifiable, Sendable {
    case bytes, bits
    public var id: String { rawValue }
}
/// What the menu bar item shows: the shield, which changes only when something happened, or the two-line rates with level meters.
public enum MenuBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case rates, symbol
    public var id: String { rawValue }
}
/// What the menu bar item shows, as one choice.
enum MenuBarContents: Hashable, CaseIterable { case octopus, total, bothWays }
extension AppSettings.ControlCenter {
    var contents: MenuBarContents {
        get { menuBarStyle == .rates ? .bothWays : numericRates ? .total : .octopus }
        set { (menuBarStyle, numericRates) = (newValue == .bothWays ? .rates : .symbol, newValue == .total) }
    }
}
public enum TimeoutAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case allow, deny, cancel
    public var id: String { rawValue }
}
/// The clone package's vendor-order lifetime menu is used as it is. Our own wording and the saved form live here.
extension LifetimeOption: @retroactive Identifiable {
    public var id: Int { menuTag }
    /// Our own menu wording (the catalog translates it).
    public var appTitle: String {
        switch self {
        case .forever: tr("Forever")
        case .untilQuit: tr("Until quit")
        case .untilLogout: tr("Until logout")
        case .untilRestart: tr("Until restart")
        case .once: tr("Once")
        case .duration(let s):
            switch s {
            case LifetimeDuration.oneMinute: tr("For 1 minute")
            case LifetimeDuration.tenMinutes: tr("For 10 minutes")
            case LifetimeDuration.twoHours: tr("For 2 hours")
            case LifetimeDuration.oneDay: tr("For 1 day")
            case LifetimeDuration.sevenDays: tr("For 7 days")
            case LifetimeDuration.thirtyDays: tr("For 30 days")
            default: tr("For %lld seconds", count: Int(s))
            }
        }
    }
    /// Seconds for date-bounded choices.
    var interval: TimeInterval? {
        if case .duration(let s) = self { return s }
        return nil
    }
    /// Settings saved before the clone package's menu existed named the options by words.
    static func legacy(_ name: String) -> LifetimeOption? {
        [
            "once": .once, "oneMinute": .duration(60), "tenMinutes": .duration(600), "twoHours": .duration(7200), "oneDay": .duration(86_400),
            "sevenDays": .duration(604_800),
            "thirtyDays": .duration(2_592_000), "untilQuit": .untilQuit, "untilLogout": .untilLogout, "untilRestart": .untilRestart, "forever": .forever
        ][name]
    }
}
/// What an answer counts for, in the words the question window uses.
public enum AlertScopeKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case host, domain, subnet, anyServer, port, localNetwork
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .host: tr("This site only")
        case .domain: tr("The whole domain")
        case .subnet: tr("The whole subnet")
        case .anyServer: tr("Any connection")
        case .port: tr("This port only")
        case .localNetwork: tr("The local network only")
        }
    }
}
public enum PortDetail: String, Codable, CaseIterable, Identifiable, Sendable {
    case anyPortAndProtocol, specificPortAnyProtocol, specificPortAndProtocol
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .anyPortAndProtocol: tr("Any port and protocol")
        case .specificPortAnyProtocol: tr("Specific port, any protocol")
        case .specificPortAndProtocol: tr("Specific port and protocol")
        }
    }
}
public enum UnknownNetworkAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case ask, deactivate, nothing, activate
    public var id: String { rawValue }
}
public enum DNSProtocolChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case https, tls, quic, udp, tcp
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .https: tr("DNS over HTTPS (DoH)")
        case .tls: tr("DNS over TLS (DoT)")
        case .quic: tr("DNS over QUIC (DoQ)")
        case .udp: tr("DNS over UDP (Do53)")
        case .tcp: tr("DNS over TCP (Do53)")
        }
    }
    var short: String {
        switch self {
        case .https: tr("HTTPS")
        case .tls: tr("TLS")
        case .quic: tr("QUIC")
        case .udp: tr("UDP")
        case .tcp: tr("TCP")
        }
    }
    var isEncrypted: Bool { self != .udp && self != .tcp }
    var defaultPort: UInt16 {
        switch self {
        case .https: 443
        case .tls, .quic: 853
        case .udp, .tcp: 53
        }
    }
}
public enum UpdateChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case release, beta
    public var id: String { rawValue }
}
public enum MonitorHierarchy: String, Codable, CaseIterable, Identifiable, Sendable {
    case process, domain, host
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .process: tr("By app")
        case .domain: tr("By site")
        case .host: tr("By server name")
        }
    }
}
public enum MonitorSort: String, Codable, CaseIterable, Identifiable, Sendable {
    case traffic, name, lastActivity, connections, denied
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .traffic: tr("Traffic volume")
        case .name: tr("Name")
        case .lastActivity: tr("Last activity")
        case .connections: tr("Number of connections")
        case .denied: tr("Blocked connections")
        }
    }
}
public enum MonitorUserScope: String, Codable, CaseIterable, Identifiable, Sendable {
    case own, all
    public var id: String { rawValue }
    var title: String { self == .own ? tr("My connections") : tr("All users (administrator)") }
}
/// How far back the Network Monitor looks. The service keeps data up to all time (history-store-design.md), so the longer ranges read
/// the day and 30-day tiers of its statistics. `all` keeps its stored value from when it meant the longest range the service kept.
public enum MonitorRange: String, Codable, CaseIterable, Identifiable, Sendable {
    case fiveMinutes, hour, day, week, month, year, all
    public var id: String { rawValue }
    /// A stored range this build does not know (a newer build wrote it, or the file is damaged) is the last hour, so an older build
    /// keeps the rest of its settings.
    public init(from decoder: any Decoder) throws {
        let text = try? decoder.singleValueContainer().decode(String.self)
        self = text.flatMap(MonitorRange.init(rawValue:)) ?? .hour
    }
    var title: String {
        switch self {
        case .fiveMinutes: tr("Last 5 minutes")
        case .hour: tr("Last hour")
        case .day: tr("Last 24 hours")
        case .week: tr("Last 7 days")
        case .month: tr("Last 30 days")
        case .year: tr("Last year")
        case .all: tr("All time")
        }
    }
    var seconds: TimeInterval? {
        switch self {
        case .fiveMinutes: 300
        case .hour: 3600
        case .day: 86_400
        case .week: 604_800
        case .month: 2_592_000
        case .year: 31_536_000
        case .all: nil
        }
    }
}

extension KeyedDecodingContainer {
    /// A saved choice, or nil when the key is missing or holds a value this build does not know (a newer build wrote it, or the file is
    /// damaged). The caller's default then stands in for that one choice: throwing would make the whole configuration unreadable, and
    /// the app would start with no rules because of a display option.
    fileprivate func decodeKnown<Choice: RawRepresentable>(_: Choice.Type, forKey key: Key) throws -> Choice? where Choice.RawValue == String {
        (try? decodeIfPresent(String.self, forKey: key)).flatMap { $0 }.flatMap(Choice.init(rawValue:))
    }
}

/// All panes' state. Each pane is its own value so views bind to one slice.
public struct AppSettings: Codable, Equatable, Sendable {
    public struct General: Codable, Equatable, Sendable {
        public var filterEnabled = true
        /// While the filter is off: when the app turns it on again. Nil until the person does.
        public var filterResumesAt: Date?
        public var showMenuBarExtra = true
        /// The welcome tour was shown (finished or skipped).
        public var welcomeShown = false
        /// The built-in telemetry blocklists were installed once; deleting one later does not bring it back.
        public var builtInBlocklistsInstalled = false
        /// "Block ads too" was ticked in the welcome, and the public ad list is not added yet: only the background service can download it.
        public var adListWanted = false
        /// LuLu's "Allow Apple programs": programs signed by Apple connect without asking when no rule covers them. Read by
        /// the service as `settings.general.allowApplePrograms`.
        public var allowApplePrograms = true
        /// LuLu's block mode, an internet kill switch: every connection is denied until it is switched off, except loopback
        /// and OpenConnection itself. Read by the service as `settings.general.blockAllTraffic`.
        public var blockAllTraffic = false
        /// What the filter does with a connection no decision reaches (the service is down, silent or overloaded), owner decision 1.
        /// Read by the service as `settings.general.filterFailMode` and fetched from there by the filter. A missing key is `allow`.
        public var filterFailMode = FilterFailMode.allow
        /// The owner's answer to the launch question about a damaged saved filter state (F-02): `allow` or `block` until the service answers.
        /// nil until answered; the filter allows until then. Read by the service as `settings.general.filterDamagedStateDefault`. A valid
        /// saved Block Everything or Silent Deny always denies.
        public var filterDamagedStateDefault: FilterDamagedDefault?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            filterEnabled = try c.decodeIfPresent(Bool.self, forKey: .filterEnabled) ?? true
            filterResumesAt = try c.decodeIfPresent(Date.self, forKey: .filterResumesAt)
            allowApplePrograms = try c.decodeIfPresent(Bool.self, forKey: .allowApplePrograms) ?? true
            blockAllTraffic = try c.decodeIfPresent(Bool.self, forKey: .blockAllTraffic) ?? false
            filterFailMode = try c.decodeIfPresent(FilterFailMode.self, forKey: .filterFailMode) ?? .allow
            filterDamagedStateDefault = try c.decodeIfPresent(FilterDamagedDefault.self, forKey: .filterDamagedStateDefault)
            builtInBlocklistsInstalled = try c.decodeIfPresent(Bool.self, forKey: .builtInBlocklistsInstalled) ?? false
            adListWanted = try c.decodeIfPresent(Bool.self, forKey: .adListWanted) ?? false
            showMenuBarExtra = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? true
            welcomeShown = try c.decodeIfPresent(Bool.self, forKey: .welcomeShown) ?? false
        }
        enum Keys: String, CodingKey {
            case filterEnabled, filterResumesAt, showMenuBarExtra, welcomeShown, builtInBlocklistsInstalled, allowApplePrograms, blockAllTraffic
            case filterFailMode, filterDamagedStateDefault, adListWanted
        }
    }
    public struct HotKeys: Codable, Equatable, Sendable {
        public var controlCenter: HotKeyCombo?
        public var monitor: HotKeyCombo?
        public init() {}
    }
    public struct ControlCenter: Codable, Equatable, Sendable {
        public var numericRates = false
        public var flashOnBlocked = true
        public var inactivityWarning = true
        public var silentModeSymbol = true
        public var rateUnit: RateUnit = .bytes
        public var menuBarStyle: MenuBarStyle = .symbol
        /// A click on the menu bar item turns protection off and on. Otherwise it opens the panel.
        public var clickSwitchesProtection = true
        /// The menu bar item shows the speed.
        var showsRate: Bool { menuBarStyle == .rates || numericRates }
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            numericRates = try c.decodeIfPresent(Bool.self, forKey: .numericRates) ?? false
            flashOnBlocked = try c.decodeIfPresent(Bool.self, forKey: .flashOnBlocked) ?? true
            inactivityWarning = try c.decodeIfPresent(Bool.self, forKey: .inactivityWarning) ?? true
            silentModeSymbol = try c.decodeIfPresent(Bool.self, forKey: .silentModeSymbol) ?? true
            rateUnit = try c.decodeKnown(RateUnit.self, forKey: .rateUnit) ?? .bytes
            menuBarStyle = try c.decodeKnown(MenuBarStyle.self, forKey: .menuBarStyle) ?? .symbol
            clickSwitchesProtection = try c.decodeIfPresent(Bool.self, forKey: .clickSwitchesProtection) ?? true
        }
        enum Keys: String, CodingKey {
            case numericRates, flashOnBlocked, inactivityWarning, silentModeSymbol, rateUnit, menuBarStyle, clickSwitchesProtection
        }
    }
    public struct Alert: Codable, Equatable, Sendable {
        public var confirmWithReturnAndEscape = true
        public var timeoutEnabled = false
        public var timeoutSeconds = 20
        public var timeoutAction: TimeoutAction = .deny
        public var defaultLifetime: LifetimeOption = .untilQuit
        public var defaultScope: AlertScopeKind = .host
        public var portDetail: PortDetail = .anyPortAndProtocol
        public var alwaysShowPortDetails = false
        public var restrictToActiveProfile = false
        /// Rules match a program by its path only (vendor default `preferPathBasedRules`).
        public var preferPathBasedRules = false
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            confirmWithReturnAndEscape = try c.decodeIfPresent(Bool.self, forKey: .confirmWithReturnAndEscape) ?? true
            timeoutEnabled = try c.decodeIfPresent(Bool.self, forKey: .timeoutEnabled) ?? false
            timeoutSeconds = try c.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 20
            timeoutAction = try c.decodeKnown(TimeoutAction.self, forKey: .timeoutAction) ?? .deny
            if let tag = try c.decodeIfPresent(Int.self, forKey: .defaultLifetimeTag), let o = LifetimeOption(menuTag: tag) {
                defaultLifetime = o
            } else if let name = try c.decodeIfPresent(String.self, forKey: .defaultLifetime), let o = LifetimeOption.legacy(name) {
                defaultLifetime = o
            }
            defaultScope = try c.decodeKnown(AlertScopeKind.self, forKey: .defaultScope) ?? .host
            portDetail = try c.decodeKnown(PortDetail.self, forKey: .portDetail) ?? .anyPortAndProtocol
            alwaysShowPortDetails = try c.decodeIfPresent(Bool.self, forKey: .alwaysShowPortDetails) ?? false
            restrictToActiveProfile = try c.decodeIfPresent(Bool.self, forKey: .restrictToActiveProfile) ?? false
            preferPathBasedRules = try c.decodeIfPresent(Bool.self, forKey: .preferPathBasedRules) ?? false
        }
        public func encode(to e: Encoder) throws {
            var c = e.container(keyedBy: Keys.self)
            try c.encode(confirmWithReturnAndEscape, forKey: .confirmWithReturnAndEscape)
            try c.encode(timeoutEnabled, forKey: .timeoutEnabled)
            try c.encode(timeoutSeconds, forKey: .timeoutSeconds)
            try c.encode(timeoutAction, forKey: .timeoutAction)
            try c.encode(defaultLifetime.menuTag, forKey: .defaultLifetimeTag)  // the vendor's own menu tag
            try c.encode(defaultScope, forKey: .defaultScope)
            try c.encode(portDetail, forKey: .portDetail)
            try c.encode(alwaysShowPortDetails, forKey: .alwaysShowPortDetails)
            try c.encode(restrictToActiveProfile, forKey: .restrictToActiveProfile)
            try c.encode(preferPathBasedRules, forKey: .preferPathBasedRules)
        }
        enum Keys: String, CodingKey {
            case confirmWithReturnAndEscape, timeoutEnabled, timeoutSeconds, timeoutAction, defaultLifetime, defaultLifetimeTag, defaultScope, portDetail,
                alwaysShowPortDetails, restrictToActiveProfile, preferPathBasedRules
        }
    }
    public struct Monitor: Codable, Equatable, Sendable {
        public var includeLocalNetwork = true
        public var hierarchy: MonitorHierarchy = .process
        public var range: MonitorRange = .hour
        public var additionalLocalRanges: [String] = []
        public var floatOnTop = false
        public var refreshSeconds = 5
        public var sort: MonitorSort = .traffic
        /// The connection log instead of the map in the middle of the Activity window.
        public var showLog = false
        public var userScope: MonitorUserScope = .own
        /// No longer used: the list of places is the service's, and `recordHistory` governs it. Kept so that settings files still decode.
        public var recordDestinations = true
        /// The service records the connection history (`settings.monitor.recordHistory`, history-store-design.md section 3). Off: nothing
        /// that names a program or a server is written to disk, the list of places included; the totals and the rule usage go on and the
        /// monitor shows live connections from memory. On by default.
        public var recordHistory = true
        /// Whether the service keeps the list of places (program and server pairs). It names programs and servers, so `recordHistory` governs it.
        public var recordsDestinations: Bool { recordHistory }
        /// Where the map's arcs start when set by hand ("Set Manually"); nil works it out from the time zone.
        public var myLocation: ManualLocation?
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            includeLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .includeLocalNetwork) ?? true
            hierarchy = try c.decodeKnown(MonitorHierarchy.self, forKey: .hierarchy) ?? .process
            range = try c.decodeIfPresent(MonitorRange.self, forKey: .range) ?? .hour
            additionalLocalRanges = try c.decodeIfPresent([String].self, forKey: .additionalLocalRanges) ?? []
            floatOnTop = try c.decodeIfPresent(Bool.self, forKey: .floatOnTop) ?? false
            refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? 5
            sort = try c.decodeKnown(MonitorSort.self, forKey: .sort) ?? .traffic
            showLog = try c.decodeIfPresent(Bool.self, forKey: .showLog) ?? false
            userScope = try c.decodeKnown(MonitorUserScope.self, forKey: .userScope) ?? .own
            recordDestinations = try c.decodeIfPresent(Bool.self, forKey: .recordDestinations) ?? true
            recordHistory = try c.decodeIfPresent(Bool.self, forKey: .recordHistory) ?? true
            myLocation = try c.decodeIfPresent(ManualLocation.self, forKey: .myLocation).flatMap { $0.isValid ? $0 : nil }
        }
        enum Keys: String, CodingKey {
            case includeLocalNetwork, hierarchy, range, additionalLocalRanges, floatOnTop, refreshSeconds, sort, showLog, userScope,
                recordDestinations, recordHistory, myLocation
        }
    }
    public struct ManualLocation: Codable, Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public var name: String
        public init(latitude: Double, longitude: Double, name: String) {
            self.latitude = latitude
            self.longitude = longitude
            self.name = name
        }
        public var isValid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) && latitude.isFinite && longitude.isFinite }
    }
    public struct Profiles: Codable, Equatable, Sendable {
        public var automaticSwitching = false
        public var unknownNetwork: UnknownNetworkAction = .ask
        public var unknownNetworkProfileID: String?
        public var rememberedNetworks = RememberedNetworks()
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            automaticSwitching = try c.decodeIfPresent(Bool.self, forKey: .automaticSwitching) ?? false
            unknownNetwork = try c.decodeKnown(UnknownNetworkAction.self, forKey: .unknownNetwork) ?? .ask
            unknownNetworkProfileID = try c.decodeIfPresent(String.self, forKey: .unknownNetworkProfileID)
            rememberedNetworks = (try? c.decode(RememberedNetworks.self, forKey: .rememberedNetworks)) ?? RememberedNetworks()
        }
        /// The profile that turns on in an unknown network, or nil. One that was deleted turns on nothing, and the choice says "None".
        func profileForUnknownNetworks(among profiles: [Profile]) -> String? {
            unknownNetworkProfileID.flatMap { id in profiles.contains { $0.id == id } ? id : nil }
        }
        enum Keys: String, CodingKey { case automaticSwitching, unknownNetwork, unknownNetworkProfileID, rememberedNetworks }
    }
    public struct Security: Codable, Equatable, Sendable {
        public var allowTerminalAccess = false
        public var allowGUIScripting = false
        /// What programs other than the app may do while a switch above is on, and until when, in seconds since 1970 (`ProgramAccessModel`).
        public var programAccess: [ProgramAccess] = []
        public var programAccessUntil: Int64?
        /// Other programs may press Allow in a question (`AnswerPress`). Unlike the access above it does not end by itself.
        public var allowProgramAnswers = false
        public var allowGlobalRuleEditing = false
        public var allowProfileSwitching = true
        public var allowRuleEditing = true
        public var allowSettingsEditing = true
        public var hideConnectionsFromOtherUsers = true
        public var filterVerification = false
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            allowTerminalAccess = try c.decodeIfPresent(Bool.self, forKey: .allowTerminalAccess) ?? false
            allowGUIScripting = try c.decodeIfPresent(Bool.self, forKey: .allowGUIScripting) ?? false
            let permitted = try c.decodeIfPresent([String].self, forKey: .programAccess) ?? []
            programAccess = ProgramAccess.allCases.filter { permitted.contains($0.rawValue) }
            programAccessUntil = try c.decodeIfPresent(Int64.self, forKey: .programAccessUntil)
            allowProgramAnswers = try c.decodeIfPresent(Bool.self, forKey: .allowProgramAnswers) ?? false
            allowGlobalRuleEditing = try c.decodeIfPresent(Bool.self, forKey: .allowGlobalRuleEditing) ?? false
            allowProfileSwitching = try c.decodeIfPresent(Bool.self, forKey: .allowProfileSwitching) ?? true
            allowRuleEditing = try c.decodeIfPresent(Bool.self, forKey: .allowRuleEditing) ?? true
            allowSettingsEditing = try c.decodeIfPresent(Bool.self, forKey: .allowSettingsEditing) ?? true
            hideConnectionsFromOtherUsers = try c.decodeIfPresent(Bool.self, forKey: .hideConnectionsFromOtherUsers) ?? true
            filterVerification = try c.decodeIfPresent(Bool.self, forKey: .filterVerification) ?? false
        }
        enum Keys: String, CodingKey {
            case allowTerminalAccess, allowGUIScripting, programAccess, programAccessUntil, allowProgramAnswers, allowGlobalRuleEditing,
                allowProfileSwitching, allowRuleEditing, allowSettingsEditing, hideConnectionsFromOtherUsers, filterVerification
        }
    }
    public struct Notifications: Codable, Equatable, Sendable {
        public var profileSwitching = true
        public var alertTimeout = true
        /// A blocklist keeps failing to update, see `ListFailureNotices`.
        public var listFailures = true
        public var enableShowNotificationRules = true
        public var enablePlaySoundRules = true
        public var soundName = "Default"
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            profileSwitching = try c.decodeIfPresent(Bool.self, forKey: .profileSwitching) ?? true
            alertTimeout = try c.decodeIfPresent(Bool.self, forKey: .alertTimeout) ?? true
            listFailures = try c.decodeIfPresent(Bool.self, forKey: .listFailures) ?? true
            enableShowNotificationRules = try c.decodeIfPresent(Bool.self, forKey: .enableShowNotificationRules) ?? true
            enablePlaySoundRules = try c.decodeIfPresent(Bool.self, forKey: .enablePlaySoundRules) ?? true
            soundName = try c.decodeIfPresent(String.self, forKey: .soundName) ?? "Default"
        }
        enum Keys: String, CodingKey {
            case profileSwitching, alertTimeout, listFailures, enableShowNotificationRules, enablePlaySoundRules, soundName
        }
    }
    public struct Update: Codable, Equatable, Sendable {
        public var automaticChecks = true
        public var channel: UpdateChannel = .release
        public var lastChecked: Date?
        public var lastResult: String?
        /// Seconds between automatic checks.
        public var interval: Double = 86400
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            automaticChecks = try c.decodeIfPresent(Bool.self, forKey: .automaticChecks) ?? true
            channel = try c.decodeKnown(UpdateChannel.self, forKey: .channel) ?? .release
            lastChecked = try c.decodeIfPresent(Date.self, forKey: .lastChecked)
            lastResult = try c.decodeIfPresent(String.self, forKey: .lastResult)
            interval = try c.decodeIfPresent(Double.self, forKey: .interval) ?? 86400
        }
        enum Keys: String, CodingKey { case automaticChecks, channel, lastChecked, lastResult, interval }
    }
    public struct Advanced: Codable, Equatable, Sendable {
        public var approveRulesAutomatically = false
        public var markNewRulesUnapproved = false
        public var markNewBlocklistEntriesUnapproved = false
        public init() {}
        public init(from d: Decoder) throws {
            let c = try d.container(keyedBy: Keys.self)
            approveRulesAutomatically = try c.decodeIfPresent(Bool.self, forKey: .approveRulesAutomatically) ?? false
            markNewRulesUnapproved = try c.decodeIfPresent(Bool.self, forKey: .markNewRulesUnapproved) ?? false
            markNewBlocklistEntriesUnapproved = try c.decodeIfPresent(Bool.self, forKey: .markNewBlocklistEntriesUnapproved) ?? false
        }
        enum Keys: String, CodingKey {
            case approveRulesAutomatically, markNewRulesUnapproved, markNewBlocklistEntriesUnapproved
        }
    }
    public var general = General()
    public var controlCenter = ControlCenter()
    public var alert = Alert()
    public var monitor = Monitor()
    public var profiles = Profiles()
    public var security = Security()
    public var dns = DNSSettings()
    public var notifications = Notifications()
    public var update = Update()
    public var advanced = Advanced()
    public var hotKeys = HotKeys()
    /// The DNS proxy's settings dictionary as JSON text, written by the installer side when it configures the proxy and carried
    /// to the service with the other settings; the proxy fetches it from there at start. nil while no proxy is configured.
    public var dnsProxy: String?
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        func get<T: Decodable>(_ key: Keys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? fallback }
        general = try get(.general, General())
        controlCenter = try get(.controlCenter, ControlCenter())
        alert = try get(.alert, Alert())
        monitor = try get(.monitor, Monitor())
        profiles = try get(.profiles, Profiles())
        security = try get(.security, Security())
        dns = try get(.dns, DNSSettings())
        notifications = try get(.notifications, Notifications())
        update = try get(.update, Update())
        advanced = try get(.advanced, Advanced())
        hotKeys = try get(.hotKeys, HotKeys())
        dnsProxy = try c.decodeIfPresent(String.self, forKey: .dnsProxy)
    }
    enum Keys: String, CodingKey { case general, controlCenter, alert, monitor, profiles, security, dns, notifications, update, advanced, hotKeys, dnsProxy }

    /// Syntax check for "additional IP ranges in the local network" entries: what the engine accepts for them (`LocalNetwork`).
    public static func validRange(_ text: String) -> Bool { LocalNetwork.isValidRange(text) }
}

// MARK: DNS
public struct DNSResolverChoice: Codable, Equatable, Sendable {
    /// What a secondary resolver starts as when the person turns it on: Cloudflare over TLS.
    public static var secondaryDefault: DNSResolverChoice { DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .tls) }
    public var preset: String?  // nil means custom
    public var dnsProtocol: DNSProtocolChoice = .https
    public var host = ""
    public var port: UInt16?
    public var spkiBase64 = ""
    public var url = ""
    /// Numeric address used to reach a resolver configured by name, so the first lookup does not need DNS. Optional.
    public var bootstrapAddress: String?
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
        dnsProtocol = try c.decodeKnown(DNSProtocolChoice.self, forKey: .dnsProtocol) ?? .https
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try c.decodeIfPresent(UInt16.self, forKey: .port)
        spkiBase64 = try c.decodeIfPresent(String.self, forKey: .spkiBase64) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        bootstrapAddress = try c.decodeIfPresent(String.self, forKey: .bootstrapAddress)
    }
    enum Keys: String, CodingKey { case preset, dnsProtocol, host, port, spkiBase64, url, bootstrapAddress }
    public init(
        preset: String? = nil, dnsProtocol: DNSProtocolChoice = .https, host: String = "", port: UInt16? = nil, spkiBase64: String = "", url: String = "",
        bootstrapAddress: String? = nil
    ) {
        self.preset = preset
        self.dnsProtocol = dnsProtocol
        self.host = host
        self.port = port
        self.spkiBase64 = spkiBase64
        self.url = url
        self.bootstrapAddress = bootstrapAddress
    }
    /// The server name that encrypted transports authenticate: the configured host when it is a name, nil for numeric hosts.
    public var serverName: String? {
        let h = (preset.flatMap { n in DNSPresets.all.first { $0.name == n }?.host } ?? host).trimmingCharacters(in: .whitespaces)
        return h.isEmpty || IPAddressSyntax.isValid(h) ? nil : h
    }
    /// Bootstrap address in force: the user's, else the preset's published one.
    public var effectiveBootstrap: String? {
        if let b = bootstrapAddress?.trimmingCharacters(in: .whitespaces), !b.isEmpty { return b }
        return preset.flatMap { n in DNSPresets.all.first { $0.name == n }?.bootstrap }
    }
    /// The server a custom choice is connected to. DoH goes to the one its URL names and never to the host.
    var reachedHost: String {
        let h = host.trimmingCharacters(in: .whitespaces)
        return dnsProtocol == .https ? URL(string: url.trimmingCharacters(in: .whitespaces))?.host ?? h : h
    }
    /// The port as it is typed. A number that is none becomes 0, which `validate` refuses: what was typed before its last digit is a port too,
    /// and one that nobody meant.
    var typedPort: Int? {
        get { port.map(Int.init) }
        set { port = newValue.map { UInt16(exactly: $0) ?? 0 } }
    }
    /// DoH has no port of its own: the URL names it.
    var hasPortField: Bool { dnsProtocol != .https }
    /// Check against the same constraints the resolver package enforces: valid host, port, HTTPS URL, 32-byte SPKI pin.
    public func validate() -> [String] {
        var out: [String] = []
        if let preset, let p = DNSPresets.all.first(where: { $0.name == preset }) {
            if !p.protocols.contains(dnsProtocol) { out.append(tr("%@ does not offer %@ in this list.", p.name, dnsProtocol.short)) }
            return out
        }
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty {
            out.append(tr("Enter the server host."))
        } else if h.contains("/") || h.contains(" ") || (dnsProtocol != .https && !Self.isServerName(h)) {
            out.append(tr("Host must be a name or address only."))
        }
        let u = url.trimmingCharacters(in: .whitespaces)
        let reached = reachedHost
        if let b = bootstrapAddress?.trimmingCharacters(in: .whitespaces), !b.isEmpty {
            if !IPAddressSyntax.isValid(b) {
                out.append(tr("The bootstrap address must be a numeric IP address."))
            } else if IPAddressSyntax.isValid(reached) {
                out.append(tr("The extra IP address is only for servers given by name."))
            }
        }
        if hasPortField, port == 0 { out.append(tr("Port must be 1-65535.")) }
        out += pinProblems()
        if dnsProtocol == .https {
            if u.isEmpty {
                out.append(tr("Enter the DoH URL."))
            } else if let parsed = try? BlocklistParser.validateSubscriptionURL(u) {
                if !Self.isServerName(parsed.host ?? "") || !(1...65535).contains(parsed.port ?? 443) {
                    out.append(tr("The server name or port in the DoH URL is not valid."))
                }
            } else {
                out.append(tr("The DoH URL must use HTTPS and carry no credentials or fragment."))
            }
        }
        return out
    }
    private func pinProblems() -> [String] {
        let pin = spkiBase64.trimmingCharacters(in: .whitespaces)
        guard !pin.isEmpty else { return [] }
        var out: [String] = []
        if let data = Data(base64Encoded: pin) {
            if data.count != 32 { out.append(tr("SPKI pin must be a base64 SHA-256 hash (32 bytes).")) }
        } else {
            out.append(tr("SPKI pin is not valid base64."))
        }
        if !dnsProtocol.isEncrypted { out.append(tr("A pin only applies to encrypted protocols.")) }
        return out
    }
    /// A numeric address, or a name of letters, digits and hyphens: what the DNS proxy takes as a server.
    private static func isServerName(_ host: String) -> Bool {
        if IPv4Address(host) != nil || IPv6Address(host) != nil { return true }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return host.utf8.count <= 253
            && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }
    }
    /// What is wrong with it as a server for "Encrypt lookups", first or backup: that it does not encrypt is one more problem there.
    public func encryptionProblems() -> [String] {
        validate() + (dnsProtocol.isEncrypted ? [] : [tr("This protocol does not encrypt lookups. Choose HTTPS, TLS or QUIC.")])
    }
    public var displayName: String { preset ?? (host.isEmpty ? tr("Custom") : host) }
}
public struct DNSPreset: Sendable {
    public let name: String
    public let jurisdiction: String
    public let host: String
    public let dohURL: String
    public let protocols: [DNSProtocolChoice]
    public let bootstrap: String?
}
public enum DNSPresets {
    /// Public resolvers by their published endpoints. Users should check each provider's own documentation.
    public static let all: [DNSPreset] = [
        DNSPreset(
            name: "Cloudflare", jurisdiction: "Global", host: "one.one.one.one", dohURL: "https://cloudflare-dns.com/dns-query",
            protocols: [.https, .tls, .quic], bootstrap: "1.1.1.1"),
        DNSPreset(
            name: "Quad9", jurisdiction: "Switzerland", host: "dns.quad9.net", dohURL: "https://dns.quad9.net/dns-query", protocols: [.https, .tls, .quic],
            bootstrap: "9.9.9.9"),
        DNSPreset(
            name: "Google", jurisdiction: "Global", host: "dns.google", dohURL: "https://dns.google/dns-query", protocols: [.https, .tls],
            bootstrap: "8.8.8.8"),
        DNSPreset(
            name: "AdGuard", jurisdiction: "Cyprus", host: "dns.adguard-dns.com", dohURL: "https://dns.adguard-dns.com/dns-query",
            protocols: [.https, .tls, .quic], bootstrap: "94.140.14.14"),
        DNSPreset(
            name: "Mullvad", jurisdiction: "Sweden", host: "dns.mullvad.net", dohURL: "https://dns.mullvad.net/dns-query", protocols: [.https, .tls],
            bootstrap: "194.242.2.2")
    ]
}
/// One domain that skips encrypted DNS. `profileID == nil` is "Effective in All Profiles".
public struct DNSException: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var domain: String
    public var plainServer: String  // optional unencrypted server IP; empty = system DNS
    public var profileID: String?
    public init(domain: String, plainServer: String = "", profileID: String? = nil) {
        self.domain = domain
        self.plainServer = plainServer
        self.profileID = profileID
    }
}
/// A profile's own resolvers, used while that profile is active.
public struct DNSProfileResolver: Codable, Equatable, Sendable {
    public var primary: DNSResolverChoice
    public var secondary: DNSResolverChoice?
    public init(primary: DNSResolverChoice, secondary: DNSResolverChoice? = nil) {
        self.primary = primary
        self.secondary = secondary
    }
}
/// What a profile does to DNS. At most one applies per profile.
public enum DNSProfileMode: String, Equatable, Sendable { case base, encryptionOff, ownResolver }

public struct DNSSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .https)
    public var secondary: DNSResolverChoice? = DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .tls)
    public var exceptions: [DNSException] = []
    /// Profiles in which encrypted DNS is off ("Disable in Profile").
    public var disabledInProfiles: [String] = []
    /// Profiles with their own resolvers. A profile is never in both this and `disabledInProfiles`.
    public var profileResolvers: [String: DNSProfileResolver] = [:]
    public var testDomainIsCustom = false
    public var testDomain = ""
    /// Pi-hole on this Mac: the DNS proxy answers names that a blocklist or a domain deny rule covers with 0.0.0.0 / ::, so
    /// they never resolve. Read by the service as `settings.dns.dnsBlocking`. On by default; needs the DNS proxy.
    public var dnsBlocking = true
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        let base = DNSSettings()
        dnsBlocking = try c.decodeIfPresent(Bool.self, forKey: .dnsBlocking) ?? true
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? base.enabled
        primary = try c.decodeIfPresent(DNSResolverChoice.self, forKey: .primary) ?? base.primary
        // A missing key takes the default resolver. A null that `encode` wrote for "no secondary" stays none.
        secondary = c.contains(.secondary) ? try c.decodeIfPresent(DNSResolverChoice.self, forKey: .secondary) : base.secondary
        exceptions = try c.decodeIfPresent([DNSException].self, forKey: .exceptions) ?? []
        disabledInProfiles = try c.decodeIfPresent([String].self, forKey: .disabledInProfiles) ?? []
        profileResolvers = try c.decodeIfPresent([String: DNSProfileResolver].self, forKey: .profileResolvers) ?? [:]
        testDomainIsCustom = try c.decodeIfPresent(Bool.self, forKey: .testDomainIsCustom) ?? false
        testDomain = try c.decodeIfPresent(String.self, forKey: .testDomain) ?? ""
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: Keys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(primary, forKey: .primary)
        try c.encode(secondary, forKey: .secondary)  // an explicit null: "no secondary", not "key missing"
        try c.encode(exceptions, forKey: .exceptions)
        try c.encode(disabledInProfiles, forKey: .disabledInProfiles)
        try c.encode(profileResolvers, forKey: .profileResolvers)
        try c.encode(testDomainIsCustom, forKey: .testDomainIsCustom)
        try c.encode(testDomain, forKey: .testDomain)
        try c.encode(dnsBlocking, forKey: .dnsBlocking)
    }
    enum Keys: String, CodingKey {
        case enabled, primary, secondary, exceptions, disabledInProfiles, profileResolvers, testDomainIsCustom, testDomain, dnsBlocking
    }

    public static let maximumExceptions = 1024
    public static let maximumProfiles = 256

    public enum ExceptionError: Error, Equatable, CustomStringConvertible {
        case invalidDomain, invalidServer, invalidProfile, duplicate, tooMany
        public var description: String {
            switch self {
            case .invalidDomain: tr("Enter a valid domain name: letters, digits, hyphens and underscores, in ASCII (punycode for international names).")
            case .invalidServer: tr("The unencrypted server must be an IP address or empty.")
            case .invalidProfile: tr("That profile identifier is not valid.")
            case .duplicate: tr("There is already an exception for that domain in that scope.")
            case .tooMany: tr("At most 1024 exceptions are supported.")
            }
        }
    }
    /// The name an exception is kept under, as the DNS proxy reads it: ASCII labels of letters, digits, hyphen and underscore, up to 63
    /// characters, 253 in all, one trailing dot allowed, no leading or trailing hyphen. A single label such as `lan` is allowed. The
    /// check is `HostnameNormalizer.asciiName`, the engine's own hostname rules without the international-name mapping.
    public static func normalizedDomain(_ text: String) -> String? { HostnameNormalizer.asciiName(text) }
    public static func validProfileID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7f }
    }
    public static func validServer(_ text: String) -> Bool {
        let s = text.trimmingCharacters(in: .whitespaces)
        return s.isEmpty || IPAddressSyntax.isValid(s)
    }

    public mutating func addException(domain: String, plainServer: String = "", profileID: String? = nil) throws {
        guard let d = Self.normalizedDomain(domain) else { throw ExceptionError.invalidDomain }
        guard Self.validServer(plainServer) else { throw ExceptionError.invalidServer }
        if let profileID, !Self.validProfileID(profileID) { throw ExceptionError.invalidProfile }
        guard exceptions.count < Self.maximumExceptions else { throw ExceptionError.tooMany }
        guard !exceptions.contains(where: { $0.domain == d && $0.profileID == profileID }) else { throw ExceptionError.duplicate }
        exceptions.append(DNSException(domain: d, plainServer: plainServer.trimmingCharacters(in: .whitespaces), profileID: profileID))
    }
    public func mode(forProfile id: String) -> DNSProfileMode {
        if profileResolvers[id] != nil { return .ownResolver }
        return disabledInProfiles.contains(id) ? .encryptionOff : .base
    }
    /// Sets what a profile does to DNS. The three states exclude each other.
    public mutating func setMode(_ mode: DNSProfileMode, forProfile id: String) {
        disabledInProfiles.removeAll { $0 == id }
        profileResolvers.removeValue(forKey: id)
        switch mode {
        case .base: break
        case .encryptionOff: disabledInProfiles.append(id)
        case .ownResolver: profileResolvers[id] = DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))
        }
    }
    /// Everything the DNS proxy would refuse, in plain words. Empty means the settings convert cleanly. `profileNames` has the name of each
    /// profile there is, by its identifier.
    public func problems(profileNames: [String: String]? = nil) -> [String] {
        var out: [String] = []
        func name(_ id: String) -> String { profileNames?[id] ?? id }
        func check(_ server: DNSResolverChoice) -> [String] { enabled ? server.encryptionProblems() : server.validate() }
        if enabled {
            out += check(primary).map { tr("DNS server: %@", $0) }
            out += (secondary.map(check) ?? []).map { tr("Backup DNS server: %@", $0) }
        }
        if exceptions.count > Self.maximumExceptions { out.append(tr("At most 1024 exceptions are supported.")) }
        var seen = Set<String>()
        for e in exceptions {
            guard let d = Self.normalizedDomain(e.domain) else {
                out.append(tr("Exception %@: not a valid domain.", e.domain))
                continue
            }
            if !Self.validServer(e.plainServer) { out.append(tr("Exception %@: the unencrypted server must be an IP address.", d)) }
            if let p = e.profileID {
                if !Self.validProfileID(p) {
                    out.append(tr("Exception %@: invalid profile.", d))
                } else if let profileNames, profileNames[p] == nil {
                    out.append(tr("Exception %@: its profile no longer exists.", d))
                }
            }
            if !seen.insert(d + "|" + (e.profileID ?? "")).inserted { out.append(tr("Exception %@: listed twice for the same scope.", d)) }
        }
        let both = Set(disabledInProfiles).intersection(profileResolvers.keys)
        for id in both.sorted() { out.append(tr("Profile %@ cannot both turn encryption off and use its own DNS server.", name(id))) }
        if Set(disabledInProfiles).union(profileResolvers.keys).count > Self.maximumProfiles { out.append(tr("At most 256 profiles can change DNS.")) }
        for (id, r) in profileResolvers.sorted(by: { $0.key < $1.key }) {
            if !Self.validProfileID(id) { out.append(tr("A DNS server is set for a profile that does not exist.")) }
            out += check(r.primary).map { tr("DNS server of profile %@: %@", name(id), $0) }
            out += (r.secondary.map(check) ?? []).map { tr("Backup DNS server of profile %@: %@", name(id), $0) }
        }
        return out
    }
    /// Active state given the current profile. Encryption stays off until a resolver validates.
    public func isEncrypting(activeProfileID: String?) -> Bool {
        guard enabled else { return false }
        if let id = activeProfileID {
            switch mode(forProfile: id) {
            case .encryptionOff: return false
            case .ownResolver: return profileResolvers[id].map { $0.primary.encryptionProblems().isEmpty } ?? false
            case .base: break
            }
        }
        return primary.encryptionProblems().isEmpty
    }
}
