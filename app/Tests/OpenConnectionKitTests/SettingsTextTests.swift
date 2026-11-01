import PolicyCore
import PolicyWire
import XCTest
@testable import OpenConnectionKit

/// The words of the settings panes that depend on a value, and the small rules the panes used to hold.
final class SettingsTextTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testEachFailModeExplainsItsTradeOff() {
        XCTAssertTrue(SettingsText.failModeDetail(.denyOnOverload).hasPrefix("Connections beyond the 256 already waiting"))
        XCTAssertTrue(SettingsText.failModeDetail(.denyAll).hasPrefix("Every connection no decision reaches is blocked"))
        XCTAssertTrue(SettingsText.failModeDetail(.allow).hasPrefix("While the service is down, too slow or overloaded"))
        XCTAssertEqual(SettingsText.failModeDetail(.unknown("future")), SettingsText.failModeDetail(.allow), "an unknown mode reads as Allow")
    }
    func testTheConfirmKeysNoteFollowsTheSetting() {
        XCTAssertEqual(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: true), "Return allows, Escape denies.")
        XCTAssertEqual(SettingsText.confirmKeysDetail(confirmWithReturnAndEscape: false), "Only ⌘-Return allows and ⌥-Return denies.")
    }
    func testTheNetworkLine() {
        let wifi = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, ssid: "Home", observedAt: t0)
        XCTAssertEqual(SettingsText.networkLine(wifi), "wifi · “Home” · en0")
        XCTAssertEqual(SettingsText.networkLine(NetworkSnapshot(satisfied: false, observedAt: t0)), "No usable connection")
        XCTAssertEqual(SettingsText.networkLine(NetworkSnapshot(satisfied: true, interfaceName: "utun3", observedAt: t0)), "utun3")
    }
    func testTheActiveProfileLineNamesHowItBecameActive() {
        XCTAssertEqual(SettingsText.activeProfileLine(name: "Home", source: nil), "Home")
        XCTAssertEqual(SettingsText.activeProfileLine(name: "Home", source: .manual), "Home (chosen by you)")
        XCTAssertEqual(SettingsText.activeProfileLine(name: "Work", source: .automatic), "Work (switched automatically)")
        XCTAssertEqual(SettingsText.activeProfileSource(.startup), "at start")
        XCTAssertEqual(SettingsText.activeProfileSource(.restored), "restored")
    }
    func testEveryNetworkOutcomeHasWords() {
        XCTAssertEqual(SettingsText.networkOutcome(.switched), "Switched to the matching profile")
        XCTAssertEqual(SettingsText.networkOutcome(.unchanged), "The matching profile was already active")
        XCTAssertEqual(SettingsText.networkOutcome(.noMatch), "No profile matches this network")
        XCTAssertEqual(SettingsText.networkOutcome(.unknownNetworkProfile), "Applied the profile chosen for unknown networks")
        XCTAssertEqual(SettingsText.networkOutcome(.disabled), "Automatic switching is off")
        XCTAssertEqual(SettingsText.networkOutcome(.offline), "No usable connection")
    }
    func testTheUnknownNetworkQuestionAndTheProfileSummary() throws {
        XCTAssertEqual(SettingsText.unknownNetworkQuestion(ssid: "Cafe"), "Joined an unknown network: Cafe. Which profile should apply?")
        XCTAssertEqual(SettingsText.unknownNetworkQuestion(ssid: nil), "Joined an unknown network. Which profile should apply?")
        try useShippedCatalogue()
        XCTAssertEqual(SettingsText.profileSummary(networks: 1, mode: "Alert"), "1 network · Alert")
        XCTAssertEqual(SettingsText.profileSummary(networks: 2, mode: "Alert"), "2 networks · Alert")
        let match = NetworkMatch(interfaceName: "en0", networkFingerprint: "0123456789abcdef", wifiSSID: "Home", vpnRemoteHostname: "vpn.example")
        XCTAssertEqual(SettingsText.networkMatchLine(match), "Wi-Fi Home, VPN vpn.example, Interface en0, Network 01234567…")
        XCTAssertEqual(SettingsText.networkMatchLine(NetworkMatch()), "")
    }
    func testFilterMismatchesAndStatisticsStatesHaveWords() {
        XCTAssertEqual(SettingsText.filterMismatchKind(.allowedWithoutAllowDecision), "allow reported without an allow decision")
        XCTAssertEqual(SettingsText.filterMismatchKind(.deniedAllowedFlow), "deny reported for an allowed flow")
        XCTAssertEqual(SettingsText.filterMismatchKind(.unknownFlow), "report for a flow the service never admitted")
        XCTAssertEqual(SettingsText.statisticsState(.ok), "Working")
        XCTAssertEqual(SettingsText.statisticsState(.rollbackDetected), "Rollback detected")
        XCTAssertEqual(SettingsText.statisticsState(.unavailable), "Unavailable")
        XCTAssertEqual(SettingsText.statisticsState(.unknown("odd")), "odd")
    }
    func testTheDNSTextsFollowTheStateOfEncryption() {
        XCTAssertEqual(SettingsText.dnsEncryptionDetail(enabled: false, encrypting: false), "Lookups are not encrypted.")
        XCTAssertEqual(SettingsText.dnsEncryptionDetail(enabled: true, encrypting: true), "Lookups use the resolvers below once the DNS proxy is active.")
        XCTAssertTrue(SettingsText.dnsEncryptionDetail(enabled: true, encrypting: false).hasPrefix("Not encrypting:"))
        XCTAssertEqual(ResolverStatus.primary(encrypting: true), .active)
        XCTAssertEqual(ResolverStatus.secondary(encrypting: true), .idle)
        XCTAssertEqual(ResolverStatus.primary(encrypting: false), .inactive)
        XCTAssertEqual(ResolverStatus.secondary(encrypting: false), .inactive)
        XCTAssertEqual([ResolverStatus.active, .idle, .inactive].map(\.text), ["Active", "Idle", "Inactive"])
        XCTAssertEqual([ResolverStatus.active, .idle, .inactive].map(\.isLive), [true, true, false])
        XCTAssertEqual(DNSResolverChoice.secondaryDefault.preset, "Cloudflare")
        XCTAssertEqual(DNSResolverChoice.secondaryDefault.dnsProtocol, .tls)
    }
    func testAnExceptionNamesItsProfileOrAllProfilesOrAGoneProfile() {
        XCTAssertEqual(SettingsText.exceptionScope(profileID: "p", profileName: "Work"), "Work")
        XCTAssertEqual(SettingsText.exceptionScope(profileID: nil, profileName: nil), "All profiles")
        XCTAssertEqual(SettingsText.exceptionScope(profileID: "gone", profileName: nil), "Unknown profile")
    }
    func testTheDestinationFileLine() throws {
        try useShippedCatalogue()
        XCTAssertEqual(SettingsText.destinationFileLine(rows: 3, fileExists: true, lastSaved: t0, problem: "disk full"), "disk full")
        let saved = SettingsText.destinationFileLine(rows: 3, fileExists: true, lastSaved: t0, problem: nil)
        XCTAssertEqual(saved, "3 rows, last written " + t0.formatted(date: .omitted, time: .standard))
        XCTAssertEqual(
            SettingsText.destinationFileLine(rows: 0, fileExists: false, lastSaved: nil, problem: nil),
            "0 rows · The file is written once a connection has been recorded.")
        XCTAssertEqual(SettingsText.destinationFileLine(rows: 1, fileExists: true, lastSaved: nil, problem: nil), "1 row")
    }
    func testASignatureLine() {
        let record = CodeRequirementRecord(
            key: "k", path: "/bin/x", requirement: "anchor apple", identifier: "com.x", teamIdentifier: "ABCDE12345", signatureKind: .developer,
            createdAt: t0, updatedAt: t0, acceptedModifications: 2)
        XCTAssertEqual(SettingsText.signatureLine(record), "Developer · Team ABCDE12345 · com.x · accepted changes 2")
    }

    func testAMonitorRangeIsAddedTrimmedOnceAndOnlyWhenValid() {
        XCTAssertEqual(LocalRangeEntry.accepted("  10.8.0.0/16 ", existing: []), "10.8.0.0/16")
        XCTAssertNil(LocalRangeEntry.accepted("10.8.0.0/16", existing: ["10.8.0.0/16"]), "already on the list")
        XCTAssertNil(LocalRangeEntry.accepted("not a range", existing: []))
        XCTAssertNil(LocalRangeEntry.accepted("", existing: []))
    }
    func testAnImportNoticeSaysWhatWasAddedAndSkipped() throws {
        try useShippedCatalogue()
        XCTAssertEqual(ImportNotice.text(imported: 12, rejected: 0), "Imported 12 entries.")
        XCTAssertEqual(ImportNotice.text(imported: 1, rejected: 0), "Imported 1 entry.")
        XCTAssertEqual(ImportNotice.text(imported: 12, rejected: 3), "Imported 12 entries; skipped 3 invalid lines.")
        XCTAssertEqual(ImportNotice.text(imported: 12, rejected: 1), "Imported 12 entries; skipped 1 invalid line.")
    }
    func testASignedAppStartsTickedAndAnUnsignedOneDoesNot() {
        var signed = CodeSignatureInfo()
        signed.signer = "Developer ID Application: Example"
        var platform = CodeSignatureInfo()
        platform.platformBinary = true
        var adHoc = CodeSignatureInfo()
        adHoc.adHoc = true
        XCTAssertFalse(InstalledAppsAllowing.startsChosen(nil))
        XCTAssertTrue(InstalledAppsAllowing.startsChosen(signed))
        XCTAssertTrue(InstalledAppsAllowing.startsChosen(platform))
        XCTAssertFalse(InstalledAppsAllowing.startsChosen(adHoc))
    }
}
