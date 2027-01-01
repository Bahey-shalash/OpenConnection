import AppKit
import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import OpenConnectionKit

/// The words of the settings panes that depend on a value.
struct SettingsTextTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test("each fail mode explains its trade-off")
    func eachFailModeExplainsItsTradeOff() {
        #expect(SettingsText.failModeDetail(.denyOnOverload).hasPrefix("When more than 256 connections wait"))
        #expect(SettingsText.failModeDetail(.denyAll).hasPrefix("Every connection no decision reaches is blocked"))
        #expect(SettingsText.failModeDetail(.allow).hasPrefix("While the service is down, too slow or overloaded"))
        #expect(SettingsText.failModeDetail(.unknown("future")) == SettingsText.failModeDetail(.allow), "an unknown mode reads as Allow")
    }

    @Test("the note on the confirm keys follows the setting")
    func noteOnTheConfirmKeysFollowsTheSetting() {
        #expect(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: true) == "Return allows, Escape blocks.")
        #expect(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: false) == "Only ⌘-Return allows and ⌥-Return blocks.")
    }

    @Test("the network line names the interface, the network and the name")
    func networkLineNamesTheInterfaceTheNetworkAndTheName() {
        let wifi = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, ssid: "Home", observedAt: t0)
        #expect(SettingsText.networkLine(wifi) == "Wi-Fi · “Home” · en0")
        let odd = NetworkSnapshot(satisfied: true, interfaceName: "utun3", interfaceKind: .other, observedAt: t0)
        #expect(SettingsText.networkLine(odd) == "utun3")
        #expect(SettingsText.networkLine(NetworkSnapshot(satisfied: false, observedAt: t0)) == "No usable connection")
        #expect(SettingsText.networkLine(NetworkSnapshot(satisfied: true, interfaceName: "utun3", observedAt: t0)) == "utun3")
    }

    @Test("a mismatch says its verdicts in the app's language", .shippedCatalogue("de"))
    func mismatchSaysItsVerdictsInTheAppsLanguage() {
        let line = SettingsText.filterMismatchLine(FilterMismatch(flowID: "f", kind: .deniedAllowedFlow, decided: .allow, reported: .deny, at: t0))
        #expect(line.contains("erlaubt") && line.contains("blockiert"), "\(line)")
        #expect(!line.contains("allow") && !line.contains("deny"), "\(line)")
    }

    @Test("the network is named in the app's language", .shippedCatalogue("de"))
    func networkIsNamedInTheAppsLanguage() {
        let cable = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wired, observedAt: t0)
        #expect(SettingsText.networkLine(cable) == "Kabel · en0")
    }

    @Test("the active profile line names how the profile became active")
    func activeProfileLineNamesHowTheProfileBecameActive() {
        #expect(SettingsText.activeProfileLine(name: "Home", source: nil) == "Home")
        #expect(SettingsText.activeProfileLine(name: "Home", source: .manual) == "Home (chosen by you)")
        #expect(SettingsText.activeProfileLine(name: "Work", source: .automatic) == "Work (switched automatically)")
        for quiet in [ActiveProfileSource.startup, .restored] { #expect(SettingsText.activeProfileLine(name: "Home", source: quiet) == "Home") }
    }

    @Test("every network outcome has words")
    func everyNetworkOutcomeHasWords() {
        #expect(SettingsText.networkOutcome(.switched, profileID: "p", active: "p") == "Switched to the matching profile")
        #expect(SettingsText.networkOutcome(.unchanged, profileID: "p", active: "p") == "The matching profile was already active")
        #expect(SettingsText.networkOutcome(.unchanged, profileID: nil, active: nil) == "No profile was on")
        #expect(SettingsText.networkOutcome(.noMatch, profileID: nil, active: nil) == "No profile matches this network")
        #expect(SettingsText.networkOutcome(.unknownNetworkProfile, profileID: "p", active: "p") == "Applied the profile chosen for unknown networks")
        #expect(SettingsText.networkOutcome(.unknownNetworkProfile, profileID: nil, active: nil) == "Turned the profile off")
        #expect(SettingsText.networkOutcome(.disabled, profileID: nil, active: nil) == "Automatic switching is off")
        #expect(SettingsText.networkOutcome(.unchanged, profileID: "p", active: "q") == "Waits: your choice or your Focus goes first")
        #expect(SettingsText.networkOutcome(.offline, profileID: nil, active: nil) == "No usable connection")
    }

    @Test("a network without a Wi-Fi name is called by its kind, and only Wi-Fi is said to miss a name", .shippedCatalogue())
    func aNetworkIsCalledByItsKind() {
        func title(_ kind: NetworkInterfaceKind?, ssid: String? = nil) -> String {
            SettingsText.networkTitle(NetworkSnapshot(satisfied: true, interfaceKind: kind, ssid: ssid, observedAt: .distantPast))
        }
        #expect(title(.wired) == "Cable network")
        #expect(title(.cellular) == "Mobile network")
        #expect(title(.wifi) == "A network without a name")
        #expect(title(.wifi, ssid: "Cafe") == "“Cafe”")
        #expect(title(nil) == "A network without a name")
        let symbols = [NetworkInterfaceKind.wifi, .wired, .cellular, .other].map { SettingsText.networkSymbol($0) }
        #expect(symbols.allSatisfy { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil })
    }

    @Test("the unknown-network question and a network match read in words", .shippedCatalogue())
    func unknownNetworkQuestionAndANetworkMatchReadInWords() {
        #expect(SettingsText.networkName(ssid: "Cafe") == "“Cafe”")
        #expect(SettingsText.networkName(ssid: nil) == "A network without a name")
        #expect(SettingsText.networkQuestion(remembers: true) == "What should happen whenever this Mac joins this network?")
        #expect(SettingsText.networkQuestion(remembers: false).hasSuffix("your answer is not remembered."))
        #expect(SettingsText.rememberedAction(.deactivate) == "Turn the Profile Off")
        #expect(SettingsText.rememberedAction(.nothing) == "Do Nothing")
        let match = NetworkMatch(interfaceName: "en0", networkFingerprint: "0123456789abcdef", wifiSSID: "Home", vpnRemoteHostname: "vpn.example")
        #expect(SettingsText.networkMatchLine(match) == "Wi-Fi Home, VPN vpn.example, Interface en0, Network 01234567…")
        let router = NetworkMatch(networkFingerprint: "gw:10.211.55.1", routerHardwareAddress: "10:00:00:00:00:01")
        #expect(SettingsText.networkMatchLine(router) == "Router 10.211.55.1")
        #expect(SettingsText.networkMatchLine(NetworkMatch(networkFingerprint: "gw:10.211.55.1", wifiSSID: "Home")) == "Wi-Fi Home, Router 10.211.55.1")
        #expect(SettingsText.networkMatchLine(NetworkMatch(networkFingerprint: "gw:10.211.55.1")) == "Router 10.211.55.1, to be confirmed")
        let shared = NetworkMatch(networkFingerprint: "gw:10.211.55.1", routerHardwareAddress: "00:00:0c:9f:f0:01")
        #expect(SettingsText.networkMatchLine(shared) == "Router 10.211.55.1, to be confirmed", "many routers have that hardware address")
        #expect(SettingsText.networkMatchLine(NetworkMatch()) == "")
        #expect(SettingsText.networkMatchLine(NetworkMatch(vpnRemoteHostname: NetworkMatch.anyVPN)) == "Any VPN")
    }

    @Test("connected VPNs are named once, by name or else by server, and one without either is said to be there", .shippedCatalogue())
    func connectedVPNsAreNamed() {
        let vpns = [VPNConnection(name: "Office", server: "a.example"), VPNConnection(server: "b.example"), VPNConnection(), VPNConnection(name: "Office")]
        #expect(SettingsText.vpnNames(vpns) == ["Office", "b.example"])
        #expect(SettingsText.vpnLine(vpns) == "Office, b.example")
        #expect(SettingsText.vpnLine([VPNConnection()]) == "Connected, without a name")
        #expect(SettingsText.vpnLine([]) == nil && SettingsText.vpnLine(nil) == nil)
    }

    @Test("filter mismatches and statistics states have words")
    func filterMismatchesAndStatisticsStatesHaveWords() {
        #expect(SettingsText.filterMismatchKind(.allowedWithoutAllowDecision) == "allow reported without an allow decision")
        #expect(SettingsText.filterMismatchKind(.deniedAllowedFlow) == "block reported for an allowed flow")
        #expect(SettingsText.filterMismatchKind(.unknownFlow) == "report for a flow the service never admitted")
        #expect(SettingsText.statisticsState(.ok) == "Working")
        #expect(SettingsText.statisticsState(.rollbackDetected) == "Rollback detected")
        #expect(SettingsText.statisticsState(.unavailable) == "Unavailable")
        #expect(SettingsText.statisticsState(.unknown("odd")) == "odd")
    }

    @Test("the DNS text follows the state of encryption")
    func dnsTextFollowsTheStateOfEncryption() {
        var dns = DNSSettings()
        func detail(_ profile: String? = nil, _ status: ResolverStatus = .inactive) -> String {
            SettingsText.dnsEncryptionDetail(dns, activeProfileID: profile, status: status)
        }
        #expect(detail() == "Lookups are not encrypted.")
        dns.enabled = true
        #expect(detail() == "Lookups use the DNS servers below once the DNS proxy runs.")
        #expect(detail(nil, .applying) == "Lookups use the DNS servers below once the DNS proxy has taken over these settings.")
        dns.primary = DNSResolverChoice(preset: "Quad9", dnsProtocol: .https)
        #expect(detail(nil, .active) == "Lookups are encrypted and go to Quad9.")
        dns.disabledInProfiles = ["travel"]
        #expect(detail("travel").hasPrefix("Lookups are not encrypted: the DNS server below is incomplete"))
        dns.secondary = DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.2")
        #expect(detail() == "The backup server below does not encrypt the lookups it answers.")
        dns.primary = DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1")
        #expect(detail() == "Lookups are not encrypted: the DNS server below uses a protocol without encryption.")
        #expect(detail("travel").contains("turns encryption off"), "a profile without encryption says so, whatever the servers are")
    }

    @Test("a server given by name says so only while no address is known to reach it by")
    func serverFoundByName() {
        var server = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.org")
        #expect(server.isFoundByName)
        server.bootstrapAddress = "192.0.2.1"
        #expect(!server.isFoundByName)
        #expect(!DNSResolverChoice(dnsProtocol: .tls, host: "192.0.2.1").isFoundByName)
        #expect(!DNSResolverChoice().isFoundByName, "nothing is typed yet")
        #expect(!DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).isFoundByName)
    }

    @Test("a DNS over HTTPS server is the one its address names, whatever stands as host")
    func httpsServerIsTheOneInItsURL() {
        let byNumber = DNSResolverChoice(dnsProtocol: .https, host: "192.0.2.1", url: "https://dns.example.org/dns-query")
        #expect(byNumber.isFoundByName, "dns.example.org is looked up first")
        #expect(byNumber.name == "dns.example.org")
        let byName = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.org", url: "https://192.0.2.7/dns-query")
        #expect(!byName.isFoundByName)
        #expect(byName.name == "192.0.2.7")
        #expect(DNSResolverChoice(dnsProtocol: .tls, host: "dot.example.org", url: "https://other.example/dns-query").name == "dot.example.org")
    }

    @Test("the files written under a new key are named in words")
    func rekeyedStoresAreNamedInWords() {
        let named = ["configuration", "settings", "state", "codeRequirements"].map(SettingsText.storeName)
        #expect(named == ["Rules", "Settings", "Saved state", "App signatures"])
        #expect(SettingsText.storeName("later") == "later", "a store this app does not know")
    }

    @Test("an exception names its profile, all profiles or a profile that is gone")
    func exceptionNamesItsProfileAllProfilesOrAProfileThatIsGone() {
        #expect(SettingsText.exceptionScope(profileID: "p", profileName: "Work") == "Work")
        #expect(SettingsText.exceptionScope(profileID: nil, profileName: nil) == "All profiles")
        #expect(SettingsText.exceptionScope(profileID: "gone", profileName: nil) == "Unknown profile")
    }

    @Test("a signature line names the kind, the team, the identifier and the accepted changes")
    func signatureLineNamesTheKindTheTeamTheIdentifierAndTheAcceptedChanges() {
        let record = CodeRequirementRecord(
            key: "k", path: "/bin/x", requirement: "anchor apple", identifier: "com.x", teamIdentifier: "ABCDE12345", signatureKind: .developer,
            createdAt: t0, updatedAt: t0, acceptedModifications: 2)
        #expect(SettingsText.signatureLine(record) == "Developer · Team ABCDE12345 · com.x · accepted changes 2")
    }

    @Test("the time of a lookup is written the way the language writes numbers")
    func theTimeOfALookupIsWrittenTheWayTheLanguageDoes() {
        #expect(SettingsText.milliseconds(9.5, locale: Locale(identifier: "de_DE")) == "9,5 ms")
        #expect(SettingsText.milliseconds(9.5, locale: Locale(identifier: "en_US")) == "9.5 ms")
        #expect(SettingsText.milliseconds(120.4, locale: Locale(identifier: "de_DE")) == "120 ms")
    }

    @Test("a choice by hand is said to end with a network only while networks choose", .shippedCatalogue("de"))
    func aChoiceByHandEndsWithANetworkOnlyWhileNetworksChoose() {
        #expect(SettingsText.choiceByHand(networksChoose: true).contains("Netzwerk"))
        #expect(SettingsText.choiceByHand(networksChoose: false) == "Ihre Wahl geht vor, bis Sie wieder Ihren Fokus wählen lassen.")
    }
}
