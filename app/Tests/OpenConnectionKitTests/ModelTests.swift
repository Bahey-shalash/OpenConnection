import XCTest
import PolicyCore
@testable import OpenConnectionKit
@testable import AgentClient

@MainActor final class ProfileControllerTests: XCTestCase {
    func testCreateValidatesNames() throws {
        let c = ProfileController(store: makeStore())
        XCTAssertThrowsError(try c.create(name: " ")) { XCTAssertEqual($0 as? ProfileError, .emptyName) }
        let p = try c.create(name: "Home", mode: .silentAllow)
        XCTAssertThrowsError(try c.create(name: "home")) { XCTAssertEqual($0 as? ProfileError, .duplicateName) }
        try c.rename(p.id, to: "House")
        XCTAssertEqual(c.profiles.first?.name, "House")
    }
    func testActivationSetsModeAndRespectsSecuritySetting() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        try c.activate(p.id)
        XCTAssertEqual(store.activeProfileID, p.id)
        XCTAssertEqual(store.mode, .silentDeny)
        XCTAssertEqual(c.active?.name, "Café")
        store.settings.security.allowProfileSwitching = false
        XCTAssertThrowsError(try c.activate(nil)) { XCTAssertEqual($0 as? ProfileError, .switchingNotAllowed) }
        XCTAssertEqual(store.activeProfileID, p.id)
        store.settings.security.allowProfileSwitching = true
        try c.activate(nil)
        XCTAssertNil(store.activeProfileID)
        XCTAssertThrowsError(try c.activate("missing"))
    }
    func testChangingActiveProfileModeUpdatesOperationMode() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let p = try c.create(name: "A")
        try c.activate(p.id)
        try c.setMode(.silentAllow, for: p.id)
        XCTAssertEqual(store.mode, .silentAllow)
    }
    func testAutomaticSwitchingAndUnknownNetworkChoices() throws {
        let store = makeStore()
        let c = ProfileController(store: store)
        let home = try c.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "HomeNet")])
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        XCTAssertNil(store.activeProfileID, "automatic switching is off by default")
        store.settings.profiles.automaticSwitching = true
        c.networkChanged(NetworkContext(wifiSSID: "HomeNet"))
        XCTAssertEqual(store.activeProfileID, home.id)
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertNotNil(c.networkQuestion)
        store.settings.profiles.unknownNetwork = .deactivate
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertNil(store.activeProfileID)
        XCTAssertNil(c.networkQuestion)
        store.settings.profiles.unknownNetwork = .activate
        store.settings.profiles.unknownNetworkProfileID = home.id
        c.networkChanged(NetworkContext(wifiSSID: "Cafe"))
        XCTAssertEqual(store.activeProfileID, home.id)
        store.settings.profiles.unknownNetwork = .ask
        c.networkChanged(NetworkContext(wifiSSID: "Library"))
        try c.answerNetworkQuestion(profileID: home.id, remember: true)
        XCTAssertEqual(store.profiles.first?.networks.count, 2)
        XCTAssertNil(c.networkQuestion)
    }
}

@MainActor final class SettingsTests: XCTestCase {
    func testSettingsCodableRoundTrip() throws {
        var s = AppSettings()
        s.alert.timeoutEnabled = true
        s.alert.defaultLifetime = .forever
        s.controlCenter.rateUnit = .bits
        s.dns.enabled = true
        s.monitor.additionalLocalRanges = ["10.8.0.0/16"]
        s.update.lastChecked = Date(timeIntervalSince1970: 1_800_000_000)
        try s.dns.addException(domain: "Corp.Example.com", plainServer: "192.0.2.53")
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try d.decode(AppSettings.self, from: e.encode(s)), s)
    }
    func testAdditionalRangeValidation() {
        for ok in ["10.0.0.0/8", "192.168.1.5", "fd00::/8", "::1"] { XCTAssertTrue(AppSettings.validRange(ok), ok) }
        for bad in ["", "10.0.0.0/33", "abc", "10.0.0/8", "fd00::/129", "1.2.3.4/x", "1.2.3.4/"] { XCTAssertFalse(AppSettings.validRange(bad), bad) }
    }
    func testDNSResolverValidation() {
        XCTAssertTrue(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(preset: "Google", dnsProtocol: .quic).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tls, host: "").validate().isEmpty)
        XCTAssertTrue(
            DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", port: 853, spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate()
                .isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: "not base64!!").validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", spkiBase64: Data(repeating: 1, count: 16).base64EncodedString()).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "http://dns.example.net/q").validate().isEmpty)
        XCTAssertTrue(DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query").validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1", spkiBase64: Data(repeating: 1, count: 32).base64EncodedString()).validate().isEmpty)
        XCTAssertFalse(DNSResolverChoice(dnsProtocol: .tcp, host: "bad host").validate().isEmpty)
    }
    func testDNSExceptionsAndEncryptionState() throws {
        var dns = DNSSettings()
        XCTAssertThrowsError(try dns.addException(domain: "bad domain!"))
        XCTAssertThrowsError(try dns.addException(domain: "a.example.com", plainServer: "nope"))
        try dns.addException(domain: "a.example.com")
        XCTAssertThrowsError(try dns.addException(domain: "A.example.com"))
        XCTAssertFalse(dns.isEncrypting(activeProfileID: nil))
        dns.enabled = true
        XCTAssertTrue(dns.isEncrypting(activeProfileID: nil))
        dns.disabledInProfiles = ["travel"]
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "travel"))
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "home"))
        dns.primary = DNSResolverChoice()
        XCTAssertFalse(dns.isEncrypting(activeProfileID: nil), "an incomplete resolver never claims encryption")
    }
    func testSettingsDriveAppState() throws {
        let model = AppModel()
        model.operationMode = .silentAllow
        XCTAssertEqual(model.store.mode, .silentAllow)
        model.filterEnabled = false
        XCTAssertFalse(model.store.settings.general.filterEnabled)
        XCTAssertEqual(model.alerts.settings().timeoutSeconds, 30)
        model.store.settings.alert.timeoutSeconds = 45
        XCTAssertEqual(model.alerts.settings().timeoutSeconds, 45)
        model.store.settings.monitor.range = .day
        XCTAssertEqual(model.monitor.range, .day)
        model.monitor.hierarchy = .domain
        XCTAssertEqual(model.store.settings.monitor.hierarchy, .domain)
        model.store.settings.security.allowRuleEditing = false
        XCTAssertTrue(model.store.editingLocked)
    }
    func testDNSTestUsesInjectedCollaborator() async {
        let model = AppModel()
        await model.runDNSTest()
        XCTAssertEqual(model.dnsTestResult?.encrypted, false)
        await model.checkForUpdates()
        XCTAssertTrue(model.updateStatus?.contains("No update feed is configured") == true)
        XCTAssertFalse(model.updates.isConfigured)
    }
}

@MainActor final class ActivationTests: XCTestCase {
    func testStubNeverActivatesAndRecordsRequests() async {
        let stub = StubSystemExtensionActivator()
        let m = ActivationModel(activator: stub)
        XCTAssertFalse(m.canRunFilter)
        for c in ActivationComponent.allCases { if case .unavailable = m.state(c) {} else { XCTFail("expected unavailable for \(c)") } }
        await m.activate(.filterExtension)
        await m.deactivate(.dnsProxy)
        XCTAssertEqual(stub.requests.count, 2)
        XCTAssertTrue(stub.requests[0].1)
        XCTAssertFalse(stub.requests[1].1)
        XCTAssertEqual(m.log.count, 4)
        XCTAssertTrue(m.busy.isEmpty)
    }
    func testCustomActivatorStatesFlowThrough() async {
        @MainActor final class Fake: SystemExtensionActivating {
            var active: Set<ActivationComponent> = []
            func state(of c: ActivationComponent) -> ActivationState { active.contains(c) ? .active : .notInstalled }
            func activate(_ c: ActivationComponent) async -> ActivationState {
                active.insert(c)
                return .active
            }
            func deactivate(_ c: ActivationComponent) async -> ActivationState {
                active.remove(c)
                return .notInstalled
            }
            var profileChanges: [String?] = []
            func activeProfileDidChange(_ id: String?) { profileChanges.append(id) }
            var uninstalls = 0
            func uninstallAll() async -> String {
                uninstalls += 1
                active.removeAll()
                return "Removed."
            }
        }
        let fake = Fake()
        let m = ActivationModel(activator: fake)
        XCTAssertFalse(m.canRunFilter)
        for c in ActivationComponent.allCases where c.required { await m.activate(c) }
        XCTAssertTrue(m.canRunFilter, "the optional packet filter extension is not needed")
        await m.deactivate(.policyDaemon)
        XCTAssertFalse(m.canRunFilter)
        await m.uninstallAll()
        XCTAssertEqual(fake.uninstalls, 1)
        XCTAssertTrue(ActivationComponent.allCases.allSatisfy { m.state($0) == .notInstalled }, "uninstall clears every component, installed or not")
        XCTAssertEqual(m.log.last, "Removed.")
    }
}

@MainActor final class ServiceConnectionTests: XCTestCase {
    func testConfigurationIsRejectedUntilPinIsComplete() throws {
        let s = ServiceConnection()
        XCTAssertFalse(s.configured)
        s.serviceName = "local.openconnection.policy"
        XCTAssertFalse(s.configured)
        s.developerTeam = "ABCDE12345"
        s.serviceBundleIdentifier = "local.openconnection.policy"
        XCTAssertTrue(s.configured)
        s.useExactDevelopmentHash = true
        XCTAssertFalse(s.configured)
        s.developmentHash = String(repeating: "ab", count: 20)
        XCTAssertTrue(s.configured)
        s.developmentHash = String(repeating: "zz", count: 20)
        XCTAssertFalse(s.configured)
        s.useExactDevelopmentHash = false
        s.serviceName = "bad name!"
        XCTAssertFalse(s.configured)
    }
    func testConnectWithoutConfigurationDoesNotAttempt() {
        let s = ServiceConnection()
        s.connect()
        XCTAssertFalse(s.authenticated)
        XCTAssertTrue(s.status.contains("Configuration rejected"))
        XCTAssertFalse(s.busy)
        s.disconnect()
        XCTAssertTrue(s.status.contains("Disconnected"))
    }
    func testSignedAppPinsTheInstalledServiceOfItsOwnTeam() {
        let s = ServiceConnection()
        XCTAssertFalse(s.useInstalledService(team: "short"))
        XCTAssertFalse(s.useInstalledService(team: "abcde12345"))
        XCTAssertFalse(s.configured)
        XCTAssertTrue(s.useInstalledService(team: "ABCDE12345"))
        XCTAssertEqual(s.serviceName, "local.openconnection.policy.agent")
        XCTAssertEqual(s.serviceBundleIdentifier, "local.openconnection.daemon")
        XCTAssertEqual(s.developerTeam, "ABCDE12345")
        XCTAssertTrue(s.privilegedService)
        XCTAssertTrue(s.reconnectAutomatically)
        XCTAssertTrue(s.configured)
        XCTAssertNil(ServiceConnection.signingTeam(of: Bundle(for: Self.self)), "a test bundle carries no signing team")
    }
    func testAnUnreachableInstalledServiceIsRetriedUntilDisconnect() async throws {
        let s = ServiceConnection()
        s.useInstalledService(team: "ABCDE12345")
        s.retryDelay = .milliseconds(50)
        s.serviceName = "local.openconnection.test.missing-\(UUID().uuidString.prefix(8))"
        s.privilegedService = false
        s.connect()
        for _ in 0..<100 where !s.status.contains("retrying") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(s.status.contains("retrying"), s.status)
        XCTAssertFalse(s.authenticated)
        s.disconnect()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(s.status.contains("Disconnected"), "disconnect ends the retries: \(s.status)")
    }
}

@MainActor final class SimulationTests: XCTestCase {
    func testAskFlowRaisesAlertAndAnswerCreatesRuleAndReevaluates() async throws {
        let model = AppModel()
        try model.store.add(
            {
                var r = Rule(id: "ask", action: .ask)
                r.process = IdentityPattern(path: "/usr/bin/curl")
                return r
            }())
        let sim = model.simulation
        sim.processPath = "/usr/bin/curl"
        sim.hostname = "files.example.org"
        sim.simulate()
        XCTAssertEqual(sim.entries.first?.decision.action, .ask)
        try await Task.sleep(for: .milliseconds(100))
        let request = try XCTUnwrap(model.alerts.current)
        XCTAssertEqual(request.processName, "curl")
        XCTAssertEqual(request.bestName, "files.example.org")
        model.alerts.choice.scope = .host
        model.alerts.choice.lifetime = .untilQuit
        await model.alerts.submit(.allow)
        XCTAssertTrue(model.alerts.pending.isEmpty)
        XCTAssertEqual(model.store.rules.count, 2)
        let saved = try XCTUnwrap(model.store.rules.last)
        XCTAssertEqual(saved.lifetime?.kind, .untilProcessExit)
        // The until-quit rule uses the simulated process instance, so it matches the same flow after refresh.
        XCTAssertNotEqual(
            sim.entries.first?.decision.action, .ask, "decision after answering is no longer Ask: \(String(describing: sim.entries.first?.decision))")
    }
    func testDomainRuleAndModeAffectSimulation() throws {
        let model = AppModel()
        let sim = model.simulation
        sim.hostname = "example.com"
        sim.selectedAction = .deny
        sim.addDomainRule()
        sim.simulate()
        XCTAssertEqual(sim.entries.first?.decision.action, .deny)
        XCTAssertEqual(model.store.metadata(for: model.store.rules[0].id).useCount, 1, "the evaluation is recorded as rule use")
        model.operationMode = .silentAllow
        sim.hostname = "other.example.org"
        sim.simulate()
        XCTAssertEqual(sim.entries.first?.decision.action, .allow)
        XCTAssertEqual(sim.notice, "Evaluated 2 synthetic flows with 1 rules. No live filtering.")
    }
    func testSampleDataLoadsValidConfiguration() throws {
        let store = makeStore()
        try SampleData.load(into: store)
        XCTAssertNoThrow(try store.configuration.validate())
        XCTAssertFalse(store.blocklists.isEmpty)
        XCTAssertFalse(RuleQuery.rules(in: store, item: .unapproved).isEmpty)
        XCTAssertFalse(RuleQuery.rules(in: store, item: .temporary).isEmpty)
    }
}

/// After a relaunch the activation screen asks the activator what is installed instead of waiting for button presses.
@MainActor final class ActivationRefreshTests: XCTestCase {
    @MainActor final class Reader: SystemExtensionActivating {
        var known: [ActivationComponent: ActivationState] = [:]
        var systemState: [ActivationComponent: ActivationState] = [.filterExtension: .active, .policyDaemon: .active]
        var refreshes = 0
        func state(of c: ActivationComponent) -> ActivationState { known[c] ?? .notInstalled }
        func refreshState() async {
            refreshes += 1
            known = systemState
        }
        func activate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll() async -> String { "" }
    }
    func testRefreshFromSystemShowsAlreadyActiveComponents() async {
        let reader = Reader()
        let m = ActivationModel(activator: reader)
        XCTAssertEqual(m.state(.filterExtension), .notInstalled, "nothing is known right after launch")
        await m.refreshFromSystem()
        XCTAssertEqual(reader.refreshes, 1)
        XCTAssertEqual(m.state(.filterExtension), .active)
        XCTAssertEqual(m.state(.policyDaemon), .active)
        XCTAssertEqual(m.state(.dnsProxy), .notInstalled)
        reader.systemState[.dnsProxy] = .active
        await m.refreshFromSystem()
        XCTAssertEqual(m.state(.dnsProxy), .active, "a second refresh picks up later changes")
        XCTAssertTrue(m.canRunFilter)
    }
    func testRefreshCreatesDeferredControllerWithoutInstalling() async {
        let reader = Reader()
        var built = 0
        let m = ActivationModel(
            activator: StubSystemExtensionActivator(),
            factory: {
                built += 1
                return reader
            })
        XCTAssertTrue(m.hasDeferredController)
        await m.refreshFromSystem()
        XCTAssertEqual(built, 1)
        XCTAssertFalse(m.hasDeferredController)
        XCTAssertEqual(m.state(.filterExtension), .active)
        await m.refreshFromSystem()
        XCTAssertEqual(built, 1, "the controller is built once")
    }
}
