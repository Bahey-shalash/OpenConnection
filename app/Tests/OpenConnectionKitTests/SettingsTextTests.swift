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
        #expect(SettingsText.failModeDetail(.denyOnOverload).hasPrefix("Connections beyond the 256 already waiting"))
        #expect(SettingsText.failModeDetail(.denyAll).hasPrefix("Every connection no decision reaches is blocked"))
        #expect(SettingsText.failModeDetail(.allow).hasPrefix("While the service is down, too slow or overloaded"))
        #expect(SettingsText.failModeDetail(.unknown("future")) == SettingsText.failModeDetail(.allow), "an unknown mode reads as Allow")
    }

    @Test("the note on the confirm keys follows the setting")
    func noteOnTheConfirmKeysFollowsTheSetting() {
        #expect(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: true) == "Return allows, Escape denies.")
        #expect(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: false) == "Only ⌘-Return allows and ⌥-Return denies.")
    }

    @Test("the network line names the interface, the network and the name")
    func networkLineNamesTheInterfaceTheNetworkAndTheName() {
        let wifi = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, ssid: "Home", observedAt: t0)
        #expect(SettingsText.networkLine(wifi) == "wifi · “Home” · en0")
        #expect(SettingsText.networkLine(NetworkSnapshot(satisfied: false, observedAt: t0)) == "No usable connection")
        #expect(SettingsText.networkLine(NetworkSnapshot(satisfied: true, interfaceName: "utun3", observedAt: t0)) == "utun3")
    }

    @Test("the active profile line names how the profile became active")
    func activeProfileLineNamesHowTheProfileBecameActive() {
        #expect(SettingsText.activeProfileLine(name: "Home", source: nil) == "Home")
        #expect(SettingsText.activeProfileLine(name: "Home", source: .manual) == "Home (chosen by you)")
        #expect(SettingsText.activeProfileLine(name: "Work", source: .automatic) == "Work (switched automatically)")
        #expect(SettingsText.activeProfileSource(.startup) == "at start")
        #expect(SettingsText.activeProfileSource(.restored) == "restored")
    }

    @Test("every network outcome has words")
    func everyNetworkOutcomeHasWords() {
        #expect(SettingsText.networkOutcome(.switched) == "Switched to the matching profile")
        #expect(SettingsText.networkOutcome(.unchanged) == "The matching profile was already active")
        #expect(SettingsText.networkOutcome(.noMatch) == "No profile matches this network")
        #expect(SettingsText.networkOutcome(.unknownNetworkProfile) == "Applied the profile chosen for unknown networks")
        #expect(SettingsText.networkOutcome(.disabled) == "Automatic switching is off")
        #expect(SettingsText.networkOutcome(.offline) == "No usable connection")
    }

    @Test("the unknown-network question and the profile summary read in words", .shippedCatalogue())
    func unknownNetworkQuestionAndTheProfileSummaryReadInWords() {
        #expect(SettingsText.unknownNetworkQuestion(ssid: "Cafe") == "Joined an unknown network: Cafe. Which profile should apply?")
        #expect(SettingsText.unknownNetworkQuestion(ssid: nil) == "Joined an unknown network. Which profile should apply?")
        #expect(SettingsText.profileSummary(networks: 1, mode: "Alert") == "1 network · Alert")
        #expect(SettingsText.profileSummary(networks: 2, mode: "Alert") == "2 networks · Alert")
        let match = NetworkMatch(interfaceName: "en0", networkFingerprint: "0123456789abcdef", wifiSSID: "Home", vpnRemoteHostname: "vpn.example")
        #expect(SettingsText.networkMatchLine(match) == "Wi-Fi Home, VPN vpn.example, Interface en0, Network 01234567…")
        #expect(SettingsText.networkMatchLine(NetworkMatch()) == "")
    }

    @Test("filter mismatches and statistics states have words")
    func filterMismatchesAndStatisticsStatesHaveWords() {
        #expect(SettingsText.filterMismatchKind(.allowedWithoutAllowDecision) == "allow reported without an allow decision")
        #expect(SettingsText.filterMismatchKind(.deniedAllowedFlow) == "deny reported for an allowed flow")
        #expect(SettingsText.filterMismatchKind(.unknownFlow) == "report for a flow the service never admitted")
        #expect(SettingsText.statisticsState(.ok) == "Working")
        #expect(SettingsText.statisticsState(.rollbackDetected) == "Rollback detected")
        #expect(SettingsText.statisticsState(.unavailable) == "Unavailable")
        #expect(SettingsText.statisticsState(.unknown("odd")) == "odd")
    }

    @Test("the DNS text follows the state of encryption")
    func dnsTextFollowsTheStateOfEncryption() {
        #expect(SettingsText.dnsEncryptionDetail(enabled: false, encrypting: false) == "Lookups are not encrypted.")
        #expect(SettingsText.dnsEncryptionDetail(enabled: true, encrypting: true) == "Lookups use the resolvers below once the DNS proxy is active.")
        #expect(SettingsText.dnsEncryptionDetail(enabled: true, encrypting: false).hasPrefix("Not encrypting:"))
    }

    @Test("an exception names its profile, all profiles or a profile that is gone")
    func exceptionNamesItsProfileAllProfilesOrAProfileThatIsGone() {
        #expect(SettingsText.exceptionScope(profileID: "p", profileName: "Work") == "Work")
        #expect(SettingsText.exceptionScope(profileID: nil, profileName: nil) == "All profiles")
        #expect(SettingsText.exceptionScope(profileID: "gone", profileName: nil) == "Unknown profile")
    }

    @Test("the destination file line says what was written, or why not", .shippedCatalogue())
    func destinationFileLineSaysWhatWasWrittenOrWhyNot() {
        #expect(SettingsText.destinationFileLine(rows: 3, fileExists: true, lastSaved: t0, problem: "disk full") == "disk full")
        let saved = SettingsText.destinationFileLine(rows: 3, fileExists: true, lastSaved: t0, problem: nil)
        #expect(saved == "3 rows, last written " + t0.formatted(date: .omitted, time: .standard))
        #expect(
            SettingsText.destinationFileLine(rows: 0, fileExists: false, lastSaved: nil, problem: nil)
                == "0 rows · The file is written once a connection has been recorded.")
        #expect(SettingsText.destinationFileLine(rows: 1, fileExists: true, lastSaved: nil, problem: nil) == "1 row")
    }

    @Test("a signature line names the kind, the team, the identifier and the accepted changes")
    func signatureLineNamesTheKindTheTeamTheIdentifierAndTheAcceptedChanges() {
        let record = CodeRequirementRecord(
            key: "k", path: "/bin/x", requirement: "anchor apple", identifier: "com.x", teamIdentifier: "ABCDE12345", signatureKind: .developer,
            createdAt: t0, updatedAt: t0, acceptedModifications: 2)
        #expect(SettingsText.signatureLine(record) == "Developer · Team ABCDE12345 · com.x · accepted changes 2")
    }
}
