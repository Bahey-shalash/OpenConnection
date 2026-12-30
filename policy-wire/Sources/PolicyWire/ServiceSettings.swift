import Foundation
import Darwin
import PolicyCore

/// The part of the app's opaque settings object that the service enforces. Everything else stays opaque.
///
/// Meaning of each setting, from the public documentation (private research notes, "Security &
/// Privacy" and "Advanced") and `private research notes` (Settings > Security, `LSUserDefaults`):
///
/// - `allowGlobalRuleEditing` (vendor `allowGlobalEditing`): rules that apply to everyone ("Anyone"/"System" owner) can
///   only be edited with administrator authority unless this is on. Here: an administrator is a configuration writer, a user the
///   host listed in `configurationWriterUserIDs` or, without that list, a member of the macOS `admin` group (`ServiceAuthorization`).
/// - `allowTerminalAccess` (vendor `allowCommandLineAccess`, "Allow access via Terminal"): the command line client, and any client that runs
///   under a terminal emulator, holds the permissions below only when this is on.
/// - `allowGUIScripting` (vendor `allowGUIScripting`): the same for a client that runs under a scripting host (AppleScript, Automator,
///   Script Editor).
/// - `programAccess` and `programAccessUntil` (clone only, `settings.security`): what those clients may do (`ProgramAccess`), and when that
///   ends, in seconds since 1970. Without a list or an end nothing is permitted, so a switch that an earlier version left on opens nothing.
/// - `allowProgramAnswers` (clone only, `settings.security`): the app takes an Allow that another program pressed. The app acts on it; the service
///   only sees to it that no program switches this on.
/// - `hideConnectionsFromOtherUsers` (vendor `respectMyPrivacy`, "Hide my connections from other users"): the monitor
///   never shows these connections to other users. Here it is one machine-wide switch.
/// - `filterVerification` (vendor `networkFilterVerificationEnabled`): the service cross-checks what the filter provider
///   reports against its own decisions and flags differences.
/// - `dnsBlocking` (clone only, `settings.dns.dnsBlocking`, default on): the DNS proxy answers names that a deny rule for a domain or
///   host blocks (blocklists included) itself, so they never resolve. Off: such names resolve and only the filter blocks the connection.
/// - `allowApplePrograms` (LuLu's "Allow Apple programs", `settings.general.allowApplePrograms`, default on): a flow that no rule matched, and
///   that the operation mode would alert for or deny, is allowed when the process (and the helper) is Apple's, judged from the running code's
///   signature (`anchor apple` or a platform binary), never from a path. Tools that run somebody else's script (`ScriptingTools`:
///   Perl, curl, shells) are left out. Deny rules and blocklists still win. Recorded as "Apple program allowed by setting".
/// - `filterEnabled` (the switch "Network Filter", `settings.general.filterEnabled`, default on). Off: every flow is allowed, no rule is
///   looked at and no name is blocked, except that `blockAllTraffic` still blocks. A backup can also switch off the policy itself.
/// - `filterResumesAt` (clone only, `settings.general.filterResumesAt`, ISO 8601): when a filter that was switched off for a while is switched on
///   again. The service does that itself (`ConfigurationService.endPauseIfDue`), so it does not depend on the app being open.
/// - `blockAllTraffic` (LuLu's block mode / a kill switch, `settings.general.blockAllTraffic`, default off): every flow is denied without a prompt,
///   rules notwithstanding, except loopback, the product's own processes and the DNS proxy's upstream traffic (`BlockAllExemptions`).
///   Takes effect when the setting is saved; nothing is stored as a rule.
/// - `filterFailMode` (clone only, `settings.general.filterFailMode`, default `allow`, owner decision 1): what the filter does with a
///   flow that ends without a policy decision (`FilterFailMode`). The filter fetches it (`ProviderRPC.filterAvailability`) and keeps the
///   last value it learned, because the cases it governs include a service that can no longer answer.
/// - `additionalLocalRanges` (vendor `additionalLocalnetAddresses`): extra addresses, ranges or CIDR blocks that count
///   as the local network, on top of RFC 1918 and the other built-in ranges.
/// - `recordHistory` (clone only, `settings.monitor.recordHistory`, default on, history-store-design.md section 3): the connection
///   history is recorded. Off: nothing that names a program or a server is written to disk; the nameless totals and the rule usage
///   go on, and the monitor shows live connections from memory only.
///
/// The app writes `{"schema":1,"settings":{"security":{...},"monitor":{...},"profiles":{...}},...}`
/// (`SettingsEnvelope`). Vendor-style flat keys at the top level are read as a fallback. A missing key takes the app's default.
public struct ServiceSettings: Equatable, Sendable {
    public var allowTerminalAccess = false
    public var allowGUIScripting = false
    /// See `programAccess` above. Nothing by default.
    public var programAccess: Set<ProgramAccess> = []
    public var programAccessUntil: Int64?
    /// See `allowProgramAnswers` above. Off by default.
    public var allowProgramAnswers = false
    public var allowGlobalRuleEditing = false
    public var allowProfileSwitching = true
    public var hideConnectionsFromOtherUsers = true
    public var filterVerification = false
    public var automaticProfileSwitching = false
    /// The app's `UnknownNetworkAction`.
    public var unknownNetwork = UnknownNetworkSetting.ask
    public var unknownNetworkProfileID: String?
    /// The answers for single networks, which go before `unknownNetwork`.
    public var rememberedNetworks = RememberedNetworks()
    public var additionalLocalRanges: [String] = []
    /// The DNS proxy's settings dictionary as JSON (`settings.dnsProxy`, a JSON text the app writes from `DNSProxySettings`). The service
    /// does not interpret it; the proxy validates it strictly. Its size is bounded by `ConfigurationWire.maximumSettingsBytes`, like the whole object's.
    public var dnsProxy: Data?
    /// What the person chose about lookups (`settings.dns`), without the switch below and the test page's fields: the app makes `dnsProxy` from it
    /// and saves that with its own rights, so a change here is a change there.
    public var dnsChoices: Data?
    /// Whether blocked names are answered by the DNS proxy (see `DNSBlockMatcher`). On by default.
    public var dnsBlocking = true
    /// See `allowApplePrograms` above. On by default.
    public var allowApplePrograms = true
    /// See `filterEnabled` above. On by default.
    public var filterEnabled = true
    /// See `filterResumesAt` above. nil when the filter stays off until a person switches it on.
    public var filterResumesAt: Date?
    /// See `blockAllTraffic` above. Off by default.
    public var blockAllTraffic = false
    /// See `filterFailMode` above. `allow` by default.
    public var filterFailMode = FilterFailMode.allow
    /// See `FilterDamagedDefault`. nil until the owner answers the launch question (F-02); the filter allows until then.
    public var filterDamagedStateDefault: FilterDamagedDefault?
    /// The app's question settings (`settings.alert`) while they have it answer Allow when nobody does, nil otherwise. The app acts on them;
    /// the service only sees to it that no program switches this on (`answersMoreQuestions`).
    public var automaticAllow: Data?
    /// The temporary rules that ran out, which the app offers to make permanent (`expiredRules` beside `settings`). For the app alone.
    public var suggestedRules: Data?
    /// See `recordHistory` above. On by default.
    public var recordHistory = true
    /// Whether the DNS proxy answers blocked names itself.
    public var blocksNames: Bool { dnsBlocking && filterEnabled }
    public init() {}

    public init(json: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return }
        let inner = root["settings"] as? [String: Any]
        let security = inner?["security"] as? [String: Any]
        let monitor = inner?["monitor"] as? [String: Any]
        let profiles = inner?["profiles"] as? [String: Any]
        func flag(_ nested: [String: Any]?, _ key: String, _ flat: String, _ fallback: Bool) -> Bool {
            (nested?[key] as? Bool) ?? (root[flat] as? Bool) ?? fallback
        }
        allowTerminalAccess = flag(security, "allowTerminalAccess", "allowCommandLineAccess", false)
        allowGUIScripting = flag(security, "allowGUIScripting", "allowGUIScripting", false)
        programAccess = Set((security?["programAccess"] as? [Any] ?? []).compactMap { ($0 as? String).flatMap(ProgramAccess.init(rawValue:)) })
        programAccessUntil = security?["programAccessUntil"] as? Int64
        allowProgramAnswers = security?["allowProgramAnswers"] as? Bool ?? false
        allowGlobalRuleEditing = flag(security, "allowGlobalRuleEditing", "allowGlobalEditing", false)
        allowProfileSwitching = flag(security, "allowProfileSwitching", "allowProfileSwitching", true)
        hideConnectionsFromOtherUsers = flag(security, "hideConnectionsFromOtherUsers", "respectMyPrivacy", true)
        filterVerification = flag(security, "filterVerification", "networkFilterVerificationEnabled", false)
        automaticProfileSwitching = flag(profiles, "automaticSwitching", "automaticProfileSwitchingEnabled", false)
        unknownNetwork = ((profiles?["unknownNetwork"] as? String).map(UnknownNetworkSetting.init(rawValue:))) ?? .ask
        unknownNetworkProfileID = profiles?["unknownNetworkProfileID"] as? String
        rememberedNetworks = RememberedNetworks(settingsValue: profiles?["rememberedNetworks"])
        dnsBlocking = ((inner?["dns"] as? [String: Any])?["dnsBlocking"] as? Bool) ?? (inner?["dnsBlocking"] as? Bool) ?? (root["dnsBlocking"] as? Bool) ?? true
        (dnsChoices, suggestedRules) = (Self.dnsChoices(inner?["dns"]), Self.written(root["expiredRules"] as? [Any]))
        let general = inner?["general"] as? [String: Any]
        allowApplePrograms = flag(general, "allowApplePrograms", "allowApplePrograms", true)
        filterEnabled = flag(general, "filterEnabled", "filterEnabled", true)
        filterResumesAt = (general?["filterResumesAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        blockAllTraffic = flag(general, "blockAllTraffic", "blockAllTraffic", false)
        filterFailMode = (general?["filterFailMode"] as? String).map(FilterFailMode.init(rawValue:)) ?? .allow
        filterDamagedStateDefault = (general?["filterDamagedStateDefault"] as? String).map(FilterDamagedDefault.init(rawValue:))
            .flatMap { $0.isKnown ? $0 : nil }
        dnsProxy = (inner?["dnsProxy"] as? String).flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        if let alert = inner?["alert"] as? [String: Any], alert["timeoutEnabled"] as? Bool == true, alert["timeoutAction"] as? String == "allow" {
            automaticAllow = try? JSONSerialization.data(withJSONObject: alert, options: .sortedKeys)
        }
        recordHistory = (monitor?["recordHistory"] as? Bool) ?? true
        additionalLocalRanges = ((monitor?["additionalLocalRanges"] ?? root["additionalLocalnetAddresses"]) as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private static func dnsChoices(_ dns: Any?) -> Data? {
        guard var choices = dns as? [String: Any] else { return nil }
        for key in ["dnsBlocking", "testDomain", "testDomainIsCustom"] { choices[key] = nil }
        return choices.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: choices, options: .sortedKeys)
    }
    private static func written(_ list: [Any]?) -> Data? {
        guard let list, !list.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: list, options: .sortedKeys)
    }
}

/// What the filter does with a flow without a decision while no valid saved state exists (the copy it keeps is damaged or unreadable), F-02.
/// `allow` (the default): allow until the service answers. `block`: block until the service answers. A valid saved closed state (Block
/// Everything or Silent Deny) denies either way.
public enum FilterDamagedDefault: WireVocabulary {
    case allow
    case block
    case unknown(String)
    public static let known: [FilterDamagedDefault] = [.allow, .block]
    public var isKnown: Bool { FilterDamagedDefault.known.contains(self) }
    public var rawValue: String {
        switch self {
        case .allow: "allow"
        case .block: "block"
        case .unknown(let text): text
        }
    }
}

/// What the filter does with a flow that ends without a policy decision: no service, a service that failed or stayed silent, a reply
/// it cannot use, a flow it cannot describe, or a full table (owner decision 1, 29 October 2026). The filter's `FailMode` maps each
/// situation to allow or deny from this value; a value this build does not know, and a filter that never learned one, mean `allow`.
public enum FilterFailMode: WireVocabulary {
    /// Every such flow is allowed: the behaviour before the setting, chosen after a live outage on 27 October 2026, when failing
    /// closed blocked every connection on the machine while the service was down.
    case allow
    /// Only overload is denied: a flow that meets a full table (256 flows already waiting for a decision, or 10,000 tracked), so a
    /// process cannot open its way past the filter. Everything else is allowed.
    case denyOnOverload
    /// Every such flow the filter can deny is denied, including all traffic while the service is down.
    case denyAll
    case unknown(String)
    public static let known: [FilterFailMode] = [.allow, .denyOnOverload, .denyAll]
    public var rawValue: String {
        switch self {
        case .allow: "allow"
        case .denyOnOverload: "denyOnOverload"
        case .denyAll: "denyAll"
        case .unknown(let text): text
        }
    }
}

/// What network discovery does on a network no profile matches (`settings.profiles.unknownNetwork`), or on one the person answered for
/// (`RememberedNetworks`).
public enum UnknownNetworkSetting: WireVocabulary {
    /// Leave the profile and let the app show its new-network alert.
    case ask
    /// Turn the active profile off.
    case deactivate
    case nothing
    /// Activate `unknownNetworkProfileID`.
    case activate
    case unknown(String)
    public static let known: [UnknownNetworkSetting] = [.ask, .deactivate, .nothing, .activate]
    public var rawValue: String {
        switch self {
        case .ask: "ask"
        case .deactivate: "deactivate"
        case .nothing: "nothing"
        case .activate: "activate"
        case .unknown(let text): text
        }
    }
}

/// Who runs the client process that is talking to the service. Decided once per connection.
public enum ClientOrigin: String, Codable, Sendable {
    /// The app, not started by a terminal emulator or scripting host.
    case direct
    /// The client is the command line tool, or it or one of its ancestors is a terminal emulator (the "access via Terminal" path).
    case terminal
    /// The client or one of its ancestors is a scripting host (osascript, Script Editor, Automator, System Events).
    case guiScripting
}

public protocol ClientOriginClassifying: Sendable {
    func origin(ofProcess pid: Int32) -> ClientOrigin
    /// What a client classified as direct must be signed as, for each of its messages; nil leaves the listener's own pin.
    var directPin: PeerCodePin? { get }
}
extension ClientOriginClassifying {
    public var directPin: PeerCodePin? { nil }
}

/// Classifies a client by its own executable and the chain of parent processes, up to eight levels. Process paths come
/// from the kernel. The client is already code-pinned, so the realistic case is a command line tool of ours started from
/// a shell inside a terminal window. Limits: a parent that exited before the connection was made is replaced by launchd
/// and hides the origin; the check is by well-known application location, not by code signature. The service therefore takes only the signed
/// app for a direct client (`SignedAppOriginClassifier`).
public struct ProcessAncestryClassifier: ClientOriginClassifying {
    public struct Entry: Sendable {
        public var path: String?
        public var parent: Int32
        public init(path: String?, parent: Int32) {
            self.path = path
            self.parent = parent
        }
    }
    private let lookup: @Sendable (Int32) -> Entry?
    private let terminals: [String]
    private let scripting: [String]
    public static let terminalApplications = [
        "/Terminal.app/", "/iTerm.app/", "/iTerm2.app/", "/Ghostty.app/", "/WezTerm.app/", "/Alacritty.app/", "/kitty.app/", "/Warp.app/", "/Hyper.app/",
        "/Tabby.app/"
    ]
    public static let scriptingHosts = [
        "/Script Editor.app/", "/Automator.app/", "/System Events.app/", "/Script Debugger.app/", "/Keyboard Maestro Engine.app/", "/usr/bin/osascript",
        "/usr/bin/osacompile"
    ]

    public init(
        lookup: @escaping @Sendable (Int32) -> Entry? = ProcessAncestryClassifier.systemLookup,
        terminalApplications: [String] = ProcessAncestryClassifier.terminalApplications, scriptingHosts: [String] = ProcessAncestryClassifier.scriptingHosts
    ) {
        self.lookup = lookup
        terminals = terminalApplications
        scripting = scriptingHosts
    }
    public func origin(ofProcess pid: Int32) -> ClientOrigin {
        var current = pid
        var seen = Set<Int32>()
        for _ in 0..<8 {
            guard current > 1, seen.insert(current).inserted, let entry = lookup(current) else { break }
            if let path = entry.path {
                if scripting.contains(where: { path.contains($0) || path == $0 }) { return .guiScripting }
                if terminals.contains(where: { path.contains($0) }) { return .terminal }
            }
            current = entry.parent
        }
        return .direct
    }
    public static let systemLookup: @Sendable (Int32) -> Entry? = { pid in
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * 1024)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
        return Entry(path: path, parent: Int32(info.pbi_ppid))
    }
}
