import Foundation
import Testing
@testable import OpenConnectionKit

/// The Advanced pane once offered "Watch for apps that read network traffic". Nothing stood behind it (the Endpoint Security part cannot run in
/// this build), so the switch promised protection that did not exist. The switch and the setting it stored were removed with it.
struct AdvancedPaneTests {
    private var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit")
    }

    @Test("the Advanced pane offers no switch for apps that read network traffic")
    func advancedPaneOffersNoWatchSwitch() throws {
        let pane = try String(contentsOf: sourcesRoot.appendingPathComponent("Views/AdvancedPane.swift"), encoding: .utf8)
        for text in ["Watch for apps", "Listening Apps", "endpointSecurity", "packetFilterMonitoring", "Berkeley Packet Filter"] {
            #expect(!pane.contains(text), "\(text) is still in the Advanced pane")
        }
    }

    /// The System page listed the same part as "Optional, unavailable", with the same promise and no way to ever turn it on.
    @Test("the System page lists only parts that can run")
    func systemPageListsOnlyPartsThatCanRun() {
        #expect(ActivationComponent.allCases == [.filterExtension, .dnsProxy, .policyDaemon])
    }

    @Test("no source names the removed packet-filter setting")
    func noSourceNamesTheRemovedSetting() throws {
        let enumerator = try #require(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        var checked = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("packetFilterMonitoring"), "\(url.lastPathComponent)")
            checked += 1
        }
        #expect(checked > 100)
    }

    /// A key stays only while something reads it. Older files that still hold `packetFilterMonitoring` load, and saving drops it (see AppSettingsTests).
    @Test("the advanced section stores only the three keys the app reads")
    func advancedSectionStoresOnlyTheKeysTheAppReads() throws {
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any])
        let keys = Set((object["advanced"] as? [String: Any] ?? [:]).keys)
        #expect(keys == ["approveRulesAutomatically", "markNewRulesUnapproved", "markNewBlocklistEntriesUnapproved"])
        let enumerator = try #require(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
        let texts = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && $0.lastPathComponent != "AppSettings.swift" }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        for key in keys {
            #expect(texts.contains { $0.contains("advanced.\(key)") }, "nothing reads advanced.\(key)")
        }
    }
}
