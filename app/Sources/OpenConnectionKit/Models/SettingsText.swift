import Foundation
import PolicyCore
import PolicyWire

/// The words of the settings panes that depend on a value: what a choice means, what the service reported, what a list holds. The panes
/// show them as they are.
enum SettingsText {
    /// The trade-off of each fail mode (owner decision 1): what passes while the service cannot decide, and what that costs.
    static func failModeDetail(_ mode: FilterFailMode) -> String {
        switch mode {
        case .denyOnOverload:
            tr(
                """
                When more than 256 connections wait for a decision, further ones are blocked, so no app can slip past by opening many at once. \
                While the service is down or too slow, connections still pass.
                """)
        case .denyAll:
            tr(
                """
                Every connection no decision reaches is blocked, including all traffic while the service is down. Takes effect once the \
                filter has heard from the service.
                """)
        case .allow, .unknown:
            tr(
                """
                While the service is down, too slow or overloaded, connections pass unchecked. Nothing stops working, but an app that opens \
                hundreds of connections at once gets some of them through.
                """)
        }
    }

    /// A file of the service that was written again under a new key, in words.
    static func storeName(_ store: String) -> String {
        switch store {
        case "configuration": tr("Rules")
        case "settings": tr("Settings")
        case "state": tr("Saved state")
        case "codeRequirements": tr("App signatures")
        default: store
        }
    }

    /// The one name of the switch that stops listed sites from being looked up, in Settings, on the DNS page and in the menus.
    static var blockInDNS: String { "Block Listed Sites in DNS" }

    /// The Alert pane's note under the confirm option.
    static func confirmKeysDetail(confirmWithReturnAndEscape: Bool) -> String {
        confirmWithReturnAndEscape ? tr("Return allows, Escape blocks.") : tr("Only ⌘-Return allows and ⌥-Return blocks.")
    }

    /// The network as the Profiles pane names it: "Wi-Fi · “Home” · en0", or that there is no usable connection.
    static func networkLine(_ snapshot: NetworkSnapshot) -> String {
        guard snapshot.satisfied else { return tr("No usable connection") }
        let parts = [snapshot.interfaceKind.flatMap(networkKind), snapshot.ssid.map { tr("“%@”", $0) }, snapshot.interfaceName]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
    /// nil for a kind that says nothing to a person; the interface's own name follows it anyway.
    private static func networkKind(_ kind: NetworkInterfaceKind) -> String? {
        switch kind {
        case .wifi: tr("Wi-Fi")
        case .wired: tr("Cable")
        case .cellular: tr("Mobile network")
        case .loopback, .other, .unknown: nil
        }
    }
    /// "Home (chosen by you)": the active profile and how it became active, where that tells the person something.
    static func activeProfileLine(name: String, source: ActiveProfileSource?) -> String {
        name + (source.flatMap(activeProfileSource).map { " (\($0))" } ?? "")
    }
    static func activeProfileSource(_ source: ActiveProfileSource) -> String? {
        switch source {
        // It was active before too. Nobody chose it now.
        case .startup, .restored: nil
        case .manual: tr("chosen by you")
        case .automatic: tr("switched automatically")
        case .focus: tr("by your Focus")
        }
    }
    /// How long a profile chosen by hand goes before the others. Without `networksChoose` no network ends the choice.
    static func choiceByHand(networksChoose: Bool) -> String {
        networksChoose
            ? tr("Your choice goes first, until you join another network you have decided on.")
            : tr("Your choice goes first, until you let your Focus choose again.")
    }
    /// What the Focus asks for: "Profile “Work” · Questions wait". nil when it asks for nothing.
    static func focusLine(_ choice: FocusChoice, profileName: (String) -> String?) -> String? {
        let parts = [
            choice.profileID.map { tr("Profile “%@”", profileName($0) ?? $0) }, choice.holdsQuestions ? tr("Questions wait") : nil
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// What the service did when this Mac joined the network. `profileID` is the profile it wanted, nil for none. `active` tells whether that is the
    /// one that is on.
    static func networkOutcome(_ outcome: NetworkSwitchOutcome, profileID: String?, active: String?) -> String {
        let chooses = [.switched, .unchanged, .unknownNetworkProfile].contains(outcome)
        if chooses, profileID != active { return tr("Waits: your choice or your Focus goes first") }
        return switch outcome {
        case .switched: tr("Switched to the matching profile")
        case .unchanged where profileID == nil: tr("No profile was on")
        case .unchanged: tr("The matching profile was already active")
        case .noMatch: tr("No profile matches this network")
        case .unknownNetworkProfile where profileID == nil: tr("Turned the profile off")
        case .unknownNetworkProfile: tr("Applied the profile chosen for unknown networks")
        case .disabled: tr("Automatic switching is off")
        case .offline: tr("No usable connection")
        }
    }
    static func networkName(ssid: String?) -> String { ssid.map { tr("“%@”", $0) } ?? tr("A network without a name") }
    /// The network in the question about it: its name, or else what kind it is. Only a Wi-Fi network has a name to miss.
    static func networkTitle(_ snapshot: NetworkSnapshot?) -> String {
        switch (snapshot?.ssid, snapshot?.interfaceKind) {
        case (nil, .wired?): tr("Cable network")
        case (nil, .cellular?): tr("Mobile network")
        case (let ssid, _): networkName(ssid: ssid)
        }
    }
    static func networkSymbol(_ kind: NetworkInterfaceKind?) -> String {
        switch kind {
        case .wifi: "wifi"
        case .wired: "cable.connector"
        case .cellular: "antenna.radiowaves.left.and.right"
        case .loopback, .other, .unknown, nil: "network"
        }
    }
    /// The question about a network the app does not know. `remembers`: this Mac can tell the network from others at the next join. `mayBeKnown`: it
    /// may be one the person already decided on, when only the router's address was noted.
    static func networkQuestion(remembers: Bool, mayBeKnown: Bool = false) -> String {
        if remembers && mayBeKnown {
            return tr(
                """
                You already chose for a network with this router address, but many networks use the same one. What should happen whenever this \
                Mac joins this network?
                """)
        }
        return remembers
            ? tr("What should happen whenever this Mac joins this network?")
            : tr("What should happen on this network now? This Mac cannot recognize it later, so your answer is not remembered.")
    }
    /// What was answered for a remembered network.
    static func rememberedAction(_ action: UnknownNetworkSetting) -> String { action == .deactivate ? tr("Turn the Profile Off") : tr("Do Nothing") }

    static func filterMismatchKind(_ kind: FilterMismatchKind) -> String {
        switch kind {
        case .allowedWithoutAllowDecision: tr("allow reported without an allow decision")
        case .deniedAllowedFlow: tr("block reported for an allowed flow")
        case .unknownFlow: tr("report for a flow the service never admitted")
        }
    }
    /// One recent mismatch: "14:02:11 · deny reported for an allowed flow · decided allowed, reported blocked".
    static func filterMismatchLine(_ mismatch: FilterMismatch) -> String {
        tr(
            "%@ · %@ · decided %@, reported %@", mismatch.at.formatted(date: .omitted, time: .standard), filterMismatchKind(mismatch.kind),
            mismatch.decided.map(verdict) ?? tr("nothing"), verdict(mismatch.reported))
    }
    private static func verdict(_ action: Action) -> String { AppAccess(action).title.lowercased() }
    static func statisticsState(_ state: TrafficStoreState) -> String {
        switch state {
        case .ok: tr("Working")
        case .rollbackDetected: tr("Rollback detected")
        case .unavailable: tr("Unavailable")
        case .unknown(let text): text
        }
    }

    /// A remembered program signature: who signed it and how often changes to it were accepted.
    static func signatureLine(_ record: CodeRequirementRecord) -> String {
        [IdentityText.kind(record.signatureKind), record.teamIdentifier.map { tr("Team %@", $0) }, record.identifier].compactMap { $0 }
            .joined(separator: " · ") + (record.acceptedModifications > 0 ? " · " + tr("accepted changes %lld", record.acceptedModifications) : "")
    }

    /// What the DNS Encryption switch explains, for the setting and whether the resolvers really encrypt now.
    static func dnsEncryptionDetail(_ dns: DNSSettings, activeProfileID: String?, status: ResolverStatus) -> String {
        guard dns.enabled else { return tr("Lookups are not encrypted.") }
        let own = activeProfileID.flatMap { dns.profileResolvers[$0] }
        if activeProfileID.map({ dns.mode(forProfile: $0) }) != .encryptionOff {
            guard (own?.primary ?? dns.primary).dnsProtocol.isEncrypted else {
                return tr("Lookups are not encrypted: the DNS server below uses a protocol without encryption.")
            }
            if let backup = own == nil ? dns.secondary : own?.secondary, !backup.dnsProtocol.isEncrypted {
                return tr("The backup server below does not encrypt the lookups it answers.")
            }
        }
        guard dns.isEncrypting(activeProfileID: activeProfileID) else {
            return tr("Lookups are not encrypted: the DNS server below is incomplete, or the active profile turns encryption off.")
        }
        switch status {
        case .active, .idle: return tr("Lookups are encrypted and go to %@.", (own?.primary ?? dns.primary).name)
        case .applying, .notApplied: return tr("Lookups use the DNS servers below once the DNS proxy has taken over these settings.")
        case .inactive: return tr("Lookups use the DNS servers below once the DNS proxy runs.")
        }
    }

    /// How long a lookup took: "9.5 ms", and "120 ms" from ten on.
    static func milliseconds(_ value: Double, locale: Locale = .current) -> String {
        String(format: value < 10 ? "%.1f ms" : "%.0f ms", locale: locale, value)
    }

    /// Why the DNS page shows no lookup.
    static func noLookups(proxyRuns: Bool) -> String {
        proxyRuns ? tr("An app's next lookup appears here.") : tr("Turn on the DNS proxy on the System page. Lookups then appear here.")
    }

    /// The badge of a DNS exception: the profile it applies in, all profiles, or a profile that is gone.
    static func exceptionScope(profileID: String?, profileName: String?) -> String {
        profileName ?? (profileID == nil ? tr("All profiles") : tr("Unknown profile"))
    }

    /// A network a profile applies in: its Wi-Fi name, VPN, interface and router, as far as they are set ("Wi-Fi Home, Interface en0").
    static func networkMatchLine(_ match: NetworkMatch) -> String {
        [
            match.wifiSSID.map { tr("Wi-Fi %@", $0) }, match.vpnRemoteHostname.map(vpnEntry),
            match.interfaceName.map { tr("Interface %@", $0) },
            match.networkFingerprint.map { networkMark($0, isEnough: !match.knowsOnlyTheRoutersAddress) }
        ].compactMap { $0 }.joined(separator: ", ")
    }
    private static func vpnEntry(_ vpn: String) -> String { vpn == NetworkMatch.anyVPN ? tr("Any VPN") : tr("VPN %@", vpn) }
    /// The connected VPNs that can be told from others, each once.
    static func vpnNames(_ vpns: [VPNConnection]) -> [String] {
        vpns.map(\.label).reduce(into: []) { names, label in if label != NetworkMatch.anyVPN, !names.contains(label) { names.append(label) } }
    }
    /// The connected VPNs as the Profiles pane names them; nil without one.
    static func vpnLine(_ vpns: [VPNConnection]?) -> String? {
        guard let vpns, !vpns.isEmpty else { return nil }
        let names = vpnNames(vpns)
        return names.isEmpty ? tr("Connected, without a name") : names.joined(separator: ", ")
    }
    /// The service marks a network by its router's address (`NetworkSnapshot.context`). Another mark, from an imported backup, means nothing to
    /// a person, so its start is enough to tell two apart. The router's address alone no longer turns anything on (`NetworkMatch`), so it says that
    /// the app will ask.
    private static func networkMark(_ fingerprint: String, isEnough: Bool) -> String {
        guard fingerprint.hasPrefix("gw:") else { return tr("Network %@…", String(fingerprint.prefix(8))) }
        let address = String(fingerprint.dropFirst(3))
        return isEnough ? tr("Router %@", address) : tr("Router %@, to be confirmed", address)
    }
}

/// The additional local-network ranges the Monitor pane lists.
enum LocalRangeEntry {
    /// The text to add to the list, or nil when it is not a valid range or is on the list already.
    static func accepted(_ text: String, existing: [String]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return AppSettings.validRange(trimmed) && !existing.contains(trimmed) ? trimmed : nil
    }
    /// Why it is not taken, said while typing.
    static func problem(_ text: String, existing: [String]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || accepted(trimmed, existing: existing) != nil { return nil }
        return existing.contains(trimmed) ? tr("This range is on the list already.") : tr("Invalid address range.")
    }
}

/// The status dot beside a DNS resolver: whether lookups really use it now.
extension DNSResolverChoice {
    /// What the page calls the server: "Quad9", or the name or address that was typed.
    var name: String { preset ?? reachedHost }
    /// The server is given by a name, with no address to reach it by: that name has to be looked up first, and nothing encrypts that yet.
    var isFoundByName: Bool {
        let name = reachedHost
        return preset == nil && !name.isEmpty && effectiveBootstrap == nil && !IPAddressSyntax.isValid(name)
    }
}

enum ResolverStatus: Equatable {
    /// `active`: the first server answers every lookup while encryption works. `idle`: the backup waits until the first one fails or is slow.
    case active, idle
    /// The DNS proxy is about to get changed settings.
    case applying
    /// The DNS proxy still runs with other settings.
    case notApplied
    case inactive
    var text: String {
        switch self {
        case .active: tr("Active")
        case .idle: tr("Idle")
        case .applying: tr("Applying…")
        case .notApplied: tr("Not applied")
        case .inactive: tr("Inactive")
        }
    }
    /// Shown green: the resolver is in use or ready.
    var isLive: Bool { self == .active || self == .idle }
}
