import Foundation
import Darwin
import PolicyCore

/// The part of the app's opaque settings object that the service enforces. Everything else stays opaque.
///
/// Meaning of each setting, from the public documentation (private research notes, "Security &
/// Privacy" and "Advanced") and `private research notes` (Settings > Security, `LSUserDefaults`):
///
/// - `allowGlobalRuleEditing` (vendor `allowGlobalEditing`): rules that apply to everyone ("Anyone"/"System" owner) can
///   only be edited with administrator authority unless this is on. Here: an administrator is a user the host listed in
///   `configurationWriterUserIDs`; without that list every pinned user counts as one.
/// - `allowTerminalAccess` (vendor `allowCommandLineAccess`, "Allow access via Terminal"): the command line client may
///   only change things when this is on. Here: a client that runs under a terminal emulator is refused configuration
///   writes unless it is on.
/// - `allowGUIScripting` (vendor `allowGUIScripting`): scripting hosts (AppleScript, Automator, Script Editor) may drive
///   the product only when this is on. Here: writes from a client running under a scripting host need it.
/// - `hideConnectionsFromOtherUsers` (vendor `respectMyPrivacy`, "Hide my connections from other users"): the monitor
///   never shows these connections to other users. Here it is one machine-wide switch.
/// - `filterVerification` (vendor `networkFilterVerificationEnabled`): the service cross-checks what the filter provider
///   reports against its own decisions and flags differences.
/// - `dnsBlocking` (clone only, `settings.dns.dnsBlocking`, default on): the DNS proxy answers names that a deny rule for a domain or
///   host blocks (blocklists included) itself, so they never resolve. Off: such names resolve and only the filter blocks the connection.
/// - `allowApplePrograms` (LuLu's "Allow Apple programs", `settings.general.allowApplePrograms`, default on): a flow that no rule matched, and
///   that the operation mode would alert for or deny, is allowed when the process (and the helper) is Apple's, judged from the running code's
///   signature (`anchor apple` or a platform binary), never from a path. Deny rules and blocklists still win. Recorded as "Apple program allowed by setting".
/// - `blockAllTraffic` (LuLu's block mode / a kill switch, `settings.general.blockAllTraffic`, default off): every flow is denied without a prompt,
///   rules notwithstanding, except loopback, the product's own processes and the DNS proxy's upstream traffic (`BlockAllExemptions`).
///   Takes effect when the setting is saved; nothing is stored as a rule.
/// - `additionalLocalRanges` (vendor `additionalLocalnetAddresses`): extra addresses, ranges or CIDR blocks that count
///   as the local network, on top of RFC 1918 and the other built-in ranges.
///
/// The app writes `{"schema":1,"settings":{"security":{...},"monitor":{...},"profiles":{...}},...}`
/// (`SettingsEnvelope`). Vendor-style flat keys at the top level are read as a fallback. A missing key takes the app's default.
public struct ServiceSettings: Equatable, Sendable {
    public var allowTerminalAccess = false
    public var allowGUIScripting = false
    public var allowGlobalRuleEditing = false
    public var allowProfileSwitching = true
    public var hideConnectionsFromOtherUsers = true
    public var filterVerification = false
    public var automaticProfileSwitching = false
    /// "ask", "deactivate", "nothing" or "activate" (the app's `UnknownNetworkAction`).
    public var unknownNetwork = "ask"
    public var unknownNetworkProfileID: String?
    public var additionalLocalRanges: [String] = []
    /// The DNS proxy's settings dictionary as JSON (`settings.dnsProxy`, a JSON text the app writes from `DNSProxySettings`). The service
    /// does not interpret it; the proxy validates it strictly at start.
    public var dnsProxy: Data?
    /// Whether blocked names are answered by the DNS proxy (see `DNSBlockMatcher`). On by default.
    public var dnsBlocking = true
    /// See `allowApplePrograms` above. On by default.
    public var allowApplePrograms = true
    /// See `blockAllTraffic` above. Off by default.
    public var blockAllTraffic = false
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
        allowGlobalRuleEditing = flag(security, "allowGlobalRuleEditing", "allowGlobalEditing", false)
        allowProfileSwitching = flag(security, "allowProfileSwitching", "allowProfileSwitching", true)
        hideConnectionsFromOtherUsers = flag(security, "hideConnectionsFromOtherUsers", "respectMyPrivacy", true)
        filterVerification = flag(security, "filterVerification", "networkFilterVerificationEnabled", false)
        automaticProfileSwitching = flag(profiles, "automaticSwitching", "automaticProfileSwitchingEnabled", false)
        unknownNetwork = (profiles?["unknownNetwork"] as? String) ?? "ask"
        unknownNetworkProfileID = profiles?["unknownNetworkProfileID"] as? String
        dnsBlocking = ((inner?["dns"] as? [String: Any])?["dnsBlocking"] as? Bool) ?? (inner?["dnsBlocking"] as? Bool) ?? (root["dnsBlocking"] as? Bool) ?? true
        let general = inner?["general"] as? [String: Any]
        allowApplePrograms = flag(general, "allowApplePrograms", "allowApplePrograms", true)
        blockAllTraffic = flag(general, "blockAllTraffic", "blockAllTraffic", false)
        dnsProxy = (inner?["dnsProxy"] as? String).flatMap { $0.isEmpty || $0.utf8.count > 65_536 ? nil : Data($0.utf8) }
        additionalLocalRanges = ((monitor?["additionalLocalRanges"] ?? root["additionalLocalnetAddresses"]) as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Fails on a range `PolicyEngine` would refuse, so a bad entry is rejected when the settings are saved rather than
    /// when the policy is next rebuilt.
    public func validateRanges() throws {
        guard additionalLocalRanges.count <= 1000 else { throw ServiceError.invalidConfiguration("Too many additional local network ranges") }
        guard !additionalLocalRanges.isEmpty else { return }
        do { _ = try PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: additionalLocalRanges)) } catch {
            throw ServiceError.invalidConfiguration("Invalid additional local network range")
        }
    }
    /// For settings already saved: removes each range `PolicyEngine` would refuse, and any beyond the limit, and returns what it
    /// removed, so one bad entry costs only itself and every other setting still applies (BUG-SVC-01).
    public mutating func dropInvalidRanges() -> [String] {
        guard (try? validateRanges()) == nil else { return [] }
        var kept: [String] = []
        var dropped: [String] = []
        for range in additionalLocalRanges {
            if kept.count < 1000, (try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [range]))) != nil {
                kept.append(range)
            } else {
                dropped.append(range)
            }
        }
        additionalLocalRanges = kept
        return dropped
    }
}

/// Who runs the client process that is talking to the service. Decided once per connection.
public enum ClientOrigin: String, Codable, Sendable {
    /// Not started by a terminal emulator or scripting host.
    case direct
    /// The client or one of its ancestors is a terminal emulator (the "access via Terminal" path).
    case terminal
    /// The client or one of its ancestors is a scripting host (osascript, Script Editor, Automator, System Events).
    case guiScripting
}

public protocol ClientOriginClassifying: Sendable {
    func origin(ofProcess pid: Int32) -> ClientOrigin
}

/// Always answers the same. For tests and for hosts that do not care.
public struct FixedClientOrigin: ClientOriginClassifying {
    public let value: ClientOrigin
    public init(_ value: ClientOrigin) { self.value = value }
    public func origin(ofProcess pid: Int32) -> ClientOrigin { value }
}

/// Classifies a client by its own executable and the chain of parent processes, up to eight levels. Process paths come
/// from the kernel. The client is already code-pinned, so the realistic case is a command line tool of ours started from
/// a shell inside a terminal window. Limits: a parent that exited before the connection was made is replaced by launchd
/// and hides the origin; the check is by well-known application location, not by code signature.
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
