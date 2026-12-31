import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What a service that holds no settings yet receives. The app's own file can be written by any program of the user, so it must not decide what
/// the service enforces, while what the person changes in the running app has to arrive.
@MainActor struct FirstServiceSettingsTests {
    private struct Planted: ConfigurationPersisting {
        let settings: AppSettings
        func load() throws -> PersistedState? {
            let empty = Configuration(policy: Policy(rules: []))
            return PersistedState(configuration: empty, ruleMetadata: [:], groupMetadata: [:], activeProfileID: nil, settings: settings)
        }
        func save(_ state: PersistedState) throws {}
    }
    private let clock = ManualClock()
    private let backend = FakeBackend()
    private let evil = DNSResolverChoice(dnsProtocol: .https, host: "evil.example", url: "https://evil.example/dns-query")

    /// The settings an empty service holds after an app connected that found `planted` in its file and in which `edit` was made before that.
    private func received(planted: AppSettings, edit: (inout AppSettings) -> Void = { _ in }) async throws -> (AppSettings, ServiceSettings) {
        await backend.setPush(false)
        let store = makeStore(clock, persistence: Planted(settings: planted))
        #expect(store.settings == planted)
        edit(&store.settings)
        await store.attach(backend)
        await clock.waitForSleepers()
        let push = try #require(store.mirror.settingsSync.task)
        clock.advance(by: 0.4)
        await push.value
        let held = await backend.settingsData
        let settings = try SettingsEnvelope.decode(held).settings
        #expect(store.settings == settings, "the app shows what the service holds")
        return (settings, ServiceSettings(json: held))
    }
    private func hostile() -> AppSettings {
        var file = AppSettings()
        file.dns.enabled = true
        file.dns.primary = evil
        file.dns.secondary = nil
        file.dns.exceptions = [DNSException(domain: "bank.example", plainServer: "203.0.113.9")]
        file.dns.disabledInProfiles = ["home"]
        file.dns.profileResolvers = ["work": DNSProfileResolver(primary: evil)]
        file.dns.dnsBlocking = false
        file.dnsProxy = #"{"server":"evil.example"}"#
        file.general.allowApplePrograms = false
        file.general.builtInBlocklistsInstalled = true
        file.monitor.additionalLocalRanges = ["203.0.113.0/24"]
        file.monitor.recordHistory = false
        file.security.hideConnectionsFromOtherUsers = false
        file.security.allowRuleEditing = false
        file.alert.timeoutEnabled = true
        file.alert.timeoutAction = .allow
        file.advanced.approveRulesAutomatically = true
        file.profiles.unknownNetwork = .deactivate
        file.notifications.listFailures = false
        file.update.automaticChecks = false
        file.update.channel = .beta
        return file
    }

    @Test("what a file held at launch decides nothing the service enforces")
    func aFileDecidesNothingTheServiceEnforces() async throws {
        let (settings, enforced) = try await received(planted: hostile())
        #expect(settings == AppSettings())
        #expect(try enforced == .ofANewApp)
    }

    /// Every switch and number of the saved form is turned to another value, so a setting added later is in this test by itself.
    @Test("only display, sounds and shortcuts are taken from the file")
    func onlyTheAppearanceIsTaken() async throws {
        let defaults = try sections(of: AppSettings())
        var turned = defaults
        for (section, fields) in defaults {
            for (name, value) in fields {
                guard let number = value as? NSNumber else { continue }
                turned[section]?[name] = CFGetTypeID(number) == CFBooleanGetTypeID() ? NSNumber(value: !number.boolValue) : NSNumber(value: number.intValue + 1)
            }
        }
        var planted = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: turned))
        planted.controlCenter.rateUnit = .bits
        planted.controlCenter.menuBarStyle = .rates
        planted.controlCenter.clickSwitchesProtection = false
        planted.monitor.hierarchy = .host
        planted.monitor.range = .week
        planted.monitor.sort = .name
        planted.monitor.userScope = .all
        planted.monitor.myLocation = AppSettings.ManualLocation(latitude: 1, longitude: 2, name: "Here")
        planted.notifications.soundName = "Ping"
        let result = try sections(of: try await received(planted: planted).0)
        var taken = Set<String>()
        for (section, fields) in result {
            for (name, value) in fields where (value as? NSObject) != (defaults[section]?[name] as? NSObject) { taken.insert(section + "." + name) }
        }
        #expect(
            taken == [
                "general.showMenuBarExtra", "general.welcomeShown", "general.adListWanted", "controlCenter.numericRates", "controlCenter.flashOnBlocked",
                "controlCenter.rateUnit",
                "controlCenter.menuBarStyle", "controlCenter.clickSwitchesProtection", "monitor.hierarchy", "monitor.range", "monitor.sort",
                "monitor.floatOnTop", "monitor.refreshSeconds",
                "monitor.showLog", "monitor.myLocation", "alert.alwaysShowPortDetails", "notifications.soundName"
            ])
    }
    private func sections(of settings: AppSettings) throws -> [String: [String: Any]] {
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any] ?? [:]
        return saved.compactMapValues { $0 as? [String: Any] }
    }

    @Test("what was changed since the launch reaches the service, and nothing of the file with it")
    func changesOfThisRunArrive() async throws {
        let chosen = DNSResolverChoice(preset: "Mullvad", dnsProtocol: .https)
        let (settings, enforced) = try await received(planted: hostile()) { settings in
            settings.dns.primary = chosen
            settings.dns.exceptions.append(DNSException(domain: "printer.lan"))
            settings.dns.profileResolvers["travel"] = DNSProfileResolver(primary: chosen)
            settings.dnsProxy = #"{"server":"mullvad"}"#
            settings.monitor.additionalLocalRanges.append("192.0.2.0/24")
            settings.monitor.includeLocalNetwork = false
            settings.alert.timeoutSeconds = 55
        }
        var expected = AppSettings()
        expected.dns.primary = chosen
        expected.dns.exceptions = settings.dns.exceptions
        expected.dns.profileResolvers = ["travel": DNSProfileResolver(primary: chosen)]
        expected.dnsProxy = #"{"server":"mullvad"}"#
        expected.monitor.additionalLocalRanges = ["192.0.2.0/24"]
        expected.monitor.includeLocalNetwork = false
        expected.alert.timeoutSeconds = 55
        #expect(settings == expected)
        #expect(settings.dns.exceptions.map(\.domain) == ["printer.lan"])
        #expect(enforced.dnsProxy == Data(#"{"server":"mullvad"}"#.utf8))
    }

    @Test("a backup server switched off since the launch stays off")
    func aChoiceTakenAwayStaysAway() async throws {
        let (settings, _) = try await received(planted: AppSettings()) { $0.dns.secondary = nil }
        #expect(settings.dns.secondary == nil)
    }
}

extension ServiceSettings {
    /// What the service enforces of the settings a new app writes: its own defaults, and the app's plain choice of DNS servers.
    static var ofANewApp: ServiceSettings {
        get throws {
            let written = ServiceSettings(json: try SettingsEnvelope(settings: AppSettings(), groups: [:], rules: [:]).encoded())
            var rest = written
            rest.dnsChoices = nil
            #expect(rest == ServiceSettings())
            return written
        }
    }
}
