import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing
import TrafficStats

@testable import PolicyService

/// How the service reads the app's settings: the app schema, the vendor's flat keys, defaults and values of the wrong type.
struct ServiceSettingsTests {
    private func settings(_ security: String = "", monitor: String = "", profiles: String = "") -> String {
        #"{"schema":1,"settings":{"security":{\#(security)},"monitor":{\#(monitor)},"profiles":{\#(profiles)}}}"#
    }

    @Test("settings parse the app's schema, the vendor's flat keys and the defaults")
    func settingsParseTheAppSchemaTheVendorFlatKeysAndDefaults() {
        let defaults = ServiceSettings(json: Data("{}".utf8))
        #expect(defaults == ServiceSettings())
        #expect(!defaults.allowTerminalAccess)
        #expect(!defaults.allowGUIScripting)
        #expect(defaults.programAccess.isEmpty)
        #expect(defaults.programAccessUntil == nil)
        #expect(!defaults.allowGlobalRuleEditing)
        #expect(defaults.hideConnectionsFromOtherUsers)
        #expect(defaults.allowProfileSwitching)
        #expect(!defaults.filterVerification)
        let app = ServiceSettings(
            json: Data(
                settings(
                    #""allowTerminalAccess":true,"allowGUIScripting":true,"allowGlobalRuleEditing":true,"hideConnectionsFromOtherUsers":false,"#
                        + #""filterVerification":true,"programAccess":["changeRules","from a later version",7],"programAccessUntil":1800000000"#,
                    monitor: #""additionalLocalRanges":["203.0.113.0/24"," 198.51.100.7 ",""]"#,
                    profiles: #""automaticSwitching":true,"unknownNetwork":"activate","unknownNetworkProfileID":"p""#
                ).utf8))
        #expect(app.allowTerminalAccess && app.allowGUIScripting && app.allowGlobalRuleEditing && app.filterVerification && app.automaticProfileSwitching)
        #expect(app.programAccess == [.changeRules], "what this version does not know permits nothing")
        #expect(app.programAccessUntil == 1_800_000_000)
        #expect(!app.hideConnectionsFromOtherUsers)
        #expect(app.additionalLocalRanges == ["203.0.113.0/24", "198.51.100.7"])
        #expect(app.unknownNetwork == .activate)
        #expect(app.unknownNetworkProfileID == "p")
        let flat = ServiceSettings(
            json: Data(
                (#"{"allowCommandLineAccess":true,"allowGUIScripting":true,"allowGlobalEditing":true,"respectMyPrivacy":false,"#
                    + #""networkFilterVerificationEnabled":true,"additionalLocalnetAddresses":["192.0.2.0/24"],"automaticProfileSwitchingEnabled":true}"#)
                    .utf8))
        #expect(flat.allowTerminalAccess && flat.allowGUIScripting && flat.allowGlobalRuleEditing && flat.filterVerification && flat.automaticProfileSwitching)
        #expect(!flat.hideConnectionsFromOtherUsers)
        #expect(flat.additionalLocalRanges == ["192.0.2.0/24"])
        #expect(throws: (any Error).self) {
            try ServiceSettings(json: Data(settings(monitor: #""additionalLocalRanges":["not-an-address"]"#).utf8)).validateRanges()
        }
    }

    @Test("the DNS proxy settings travel as opaque JSON text in the app settings")
    func dnsProxySettingsTravelAsOpaqueJSONTextInTheAppSettings() throws {
        let text = #"{"schema":1,"source":"system"}"#
        let envelope = try JSONSerialization.data(withJSONObject: ["schema": 1, "settings": ["dnsProxy": text, "security": [:] as [String: Any]]])
        #expect(ServiceSettings(json: envelope).dnsProxy == Data(text.utf8))
        #expect(try ServiceSettings(json: JSONSerialization.data(withJSONObject: ["settings": ["dnsProxy": ""]])).dnsProxy == nil)
        #expect(
            try ServiceSettings(json: JSONSerialization.data(withJSONObject: ["settings": ["dnsProxy": ["schema": 1]]])).dnsProxy == nil,
            "only JSON text is carried")
    }

    @Test("DNS blocking is on by default and is read from the dns group")
    func dnsBlockingSettingDefaultsOnAndReadsFromTheDnsGroup() {
        #expect(ServiceSettings().dnsBlocking)
        #expect(ServiceSettings(json: Data(#"{"schema":1,"settings":{"dns":{}}}"#.utf8)).dnsBlocking)
        #expect(!(ServiceSettings(json: Data(#"{"schema":1,"settings":{"dns":{"dnsBlocking":false}}}"#.utf8)).dnsBlocking))
        #expect(!(ServiceSettings(json: Data(#"{"dnsBlocking":false}"#.utf8)).dnsBlocking))
    }

    @Test("the record history setting is on by default")
    func recordHistoryIsOnByDefault() {
        #expect(ServiceSettings().recordHistory)
    }

    @Test(
        "the record history setting is parsed and a missing key means on",
        arguments: [
            (#"{"schema":1,"settings":{}}"#, true), (#"{"schema":1,"settings":{"monitor":{}}}"#, true),
            (#"{"schema":1,"settings":{"monitor":{"recordHistory":false}}}"#, false), (#"{"schema":1,"settings":{"monitor":{"recordHistory":true}}}"#, true),
            (#"{"schema":1,"settings":{"monitor":{"recordHistory":"no"}}}"#, true), (#"{"recordHistory":false}"#, true), ("not json", true)
        ])
    func theSettingIsParsedAndAMissingKeyIsOn(json: String, on: Bool) {
        #expect(ServiceSettings(json: Data(json.utf8)).recordHistory == on, "\(json)")
    }

    @Test("the Apple and Block All settings take their defaults, nest, and ignore a value of the wrong type")
    func settingsDefaultsAndKeys() {
        let defaults = ServiceSettings(json: Data("{}".utf8))
        #expect(defaults.allowApplePrograms)
        #expect(!defaults.blockAllTraffic)
        #expect(defaults.filterEnabled && defaults.blocksNames)
        let off = ServiceSettings(json: Data(#"{"settings":{"general":{"filterEnabled":false}}}"#.utf8))
        #expect(!off.filterEnabled && !off.blocksNames, "a filter that is off blocks no names either")
        #expect(TrafficControls(defaults) == TrafficControls(allowApplePrograms: true, blockAllTraffic: false))
        let nested = ServiceSettings(json: Data(#"{"schema":1,"settings":{"general":{"allowApplePrograms":false,"blockAllTraffic":true}}}"#.utf8))
        #expect(!nested.allowApplePrograms)
        #expect(nested.blockAllTraffic)
        let flat = ServiceSettings(json: Data(#"{"allowApplePrograms":false,"blockAllTraffic":true}"#.utf8))
        #expect(!flat.allowApplePrograms)
        #expect(flat.blockAllTraffic)
        // The nested key wins over a flat one; other sections do not leak in.
        let both = ServiceSettings(
            json: Data(#"{"allowApplePrograms":false,"settings":{"general":{"allowApplePrograms":true},"security":{"blockAllTraffic":true}}}"#.utf8))
        #expect(both.allowApplePrograms)
        #expect(!both.blockAllTraffic)
        // A value of the wrong type is ignored, not read as true.
        let wrong = ServiceSettings(json: Data(#"{"settings":{"general":{"allowApplePrograms":"no","blockAllTraffic":"yes"}}}"#.utf8))
        #expect(wrong.allowApplePrograms)
        #expect(!wrong.blockAllTraffic)
    }
}
