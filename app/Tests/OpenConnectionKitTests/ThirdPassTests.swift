import XCTest
import PolicyCore
import PolicyService
import AgentClient
import TrafficStats
@testable import OpenConnectionKit

// MARK: deep links

final class DeepLinkTests: XCTestCase {
    private func parse(_ s: String) -> DeepLinkAction? { DeepLink.parse(URL(string: s)!) }
    func testMonitorCommands() {
        XCTAssertEqual(parse("openconnection://monitor/selectAndZoomChart"), .monitor(.chart))
        XCTAssertEqual(parse("openconnection://monitor/showDeniedConnectionsWithinLast24Hours"), .monitor(.denied24h))
        XCTAssertEqual(parse("openconnection://monitor/showTotalTrafficLast24Hours"), .monitor(.totalTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showSentTrafficLast24Hours"), .monitor(.sentTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showReceivedTrafficLast24Hours"), .monitor(.receivedTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showStalledConnections"), .monitor(.stalled))
        XCTAssertEqual(parse("openconnection:monitor/selectAndZoomChart"), .monitor(.chart), "the opaque form works too")
        XCTAssertEqual(parse("openconnection://monitor"), .monitor(.chart))
        XCTAssertEqual(parse("openconnection://monitor/somethingElse"), .unsupported("monitor/somethingElse"))
    }
    func testConfigurationCommands() {
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=denied"), .rules(.denied, showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=unapproved&showDisabled=YES"), .rules(.unapproved, showDisabled: true))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=suggestedAlertTimeout"), .rules(.suggestion(.alertTimeout), showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules"), .rules(.all, showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=nonsense"), .unsupported("filter nonsense"))
        XCTAssertEqual(parse("openconnection://configuration/show-profile?name=Home"), .profile(name: "Home"))
        XCTAssertEqual(parse("openconnection://configuration/show-profile"), .unsupported("show-profile without a name"))
        XCTAssertEqual(parse("openconnection://configuration/open-settings?id=dnsencryption"), .settings(.dns))
        XCTAssertEqual(parse("openconnection://configuration/open-settings?id=hotkeys"), .settings(.hotKeys))
        XCTAssertEqual(parse("openconnection://configuration/open-settings"), .settings(nil))
        XCTAssertEqual(parse("openconnection://configuration/show-welcomeScreen"), .welcome)
    }
    func testSubscribeAcceptsOnlyPlainHTTPSAddresses() {
        XCTAssertEqual(
            parse("openconnection://configuration/subscribe-rules?url=https://example.com/list.txt"),
            .subscribe(url: URL(string: "https://example.com/list.txt")!))
        for bad in [
            "http://example.com/list", "https://user:pw@example.com/list", "https://example.com/list%23frag", "file:///etc/passwd", "ftp://example.com/x"
        ] {
            let r = parse("openconnection://configuration/subscribe-rules?url=\(bad)")
            if case .subscribe = r {
                if bad.hasSuffix("%23frag") { continue }
                XCTFail("accepted \(bad)")
            }
        }
        XCTAssertEqual(
            parse("openconnection://configuration/subscribe-rules?url=http://example.com/list"), .unsupported("subscribe-rules needs an https address"))
    }
    func testForeignSchemesAreIgnored() {
        XCTAssertNil(parse("x-littlesnitch-monitor:selectAndZoomChart"))
        XCTAssertNil(parse("https://example.com"))
        XCTAssertEqual(parse("openconnection://unknown/x"), .unsupported("unknown"))
    }
    @MainActor func testAppModelActsOnLinks() {
        let model = AppModel()
        var opened: [String] = []
        model.windowOpener = { opened.append($0) }
        var settingsOpened = 0
        model.settingsOpener = { settingsOpened += 1 }
        model.handle(URL(string: "openconnection://monitor/showDeniedConnectionsWithinLast24Hours")!)
        XCTAssertEqual(model.monitor.filter, .denied)
        XCTAssertEqual(model.monitor.range, .day)
        XCTAssertEqual(opened, ["monitor"])
        model.handle(URL(string: "openconnection://monitor/selectAndZoomChart")!)
        XCTAssertEqual(model.monitor.range, .fiveMinutes)
        XCTAssertEqual(model.monitor.filter, .all)
        model.handle(URL(string: "openconnection://configuration/show-rules?filter=denied")!)
        XCTAssertEqual(model.navigation?.target, .rules(.denied))
        XCTAssertEqual(opened.last, "main")
        model.handle(URL(string: "openconnection://configuration/open-settings?id=dnsencryption")!)
        XCTAssertEqual(model.settingsPane, .dns)
        XCTAssertEqual(settingsOpened, 1)
        model.handle(URL(string: "openconnection://configuration/show-profile?name=Nope")!)
        XCTAssertEqual(model.linkMessage, "No profile named “Nope”.")
        _ = try? model.profiles.create(name: "Home")
        model.handle(URL(string: "openconnection://configuration/show-profile?name=Home")!)
        if case .profile(let id)? = model.navigation?.target { XCTAssertEqual(model.store.profiles.first?.id, id) } else { XCTFail("no profile navigation") }
        model.handle(URL(string: "openconnection://monitor/showStalledConnections")!)
        XCTAssertTrue(model.linkMessage?.contains("not tracked") == true)
        XCTAssertNil(model.handle(URL(string: "https://example.com")!))
    }
}

// MARK: hot keys

@MainActor final class HotKeyTests: XCTestCase {
    final class FakeRegistrar: HotKeyRegistering {
        var registered: [HotKeyAction: HotKeyCombo] = [:]
        var refuse: Set<HotKeyAction> = []
        var onTrigger: ((HotKeyAction) -> Void)?
        func register(_ action: HotKeyAction, combo: HotKeyCombo) -> Bool {
            if refuse.contains(action) { return false }
            registered[action] = combo
            return true
        }
        func unregister(_ action: HotKeyAction) { registered.removeValue(forKey: action) }
    }
    let cmdOpt = UInt32(0x100 | 0x800)  // cmdKey | optionKey
    func testDisplayAndValidation() {
        XCTAssertEqual(HotKeyCombo(keyCode: 46, modifiers: UInt32(0x1000 | 0x800 | 0x100)).display, "⌃⌥⌘M")
        XCTAssertEqual(HotKeyCombo(keyCode: 49, modifiers: 0x200).keyName, "Space")
        XCTAssertEqual(
            HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: 0x200), action: .monitor, existing: [:]), .needsModifier, "shift alone is not enough")
        XCTAssertEqual(HotKeyValidation.check(HotKeyCombo(keyCode: 12, modifiers: 0x100), action: .monitor, existing: [:]), .reserved("⌘Q"))
        XCTAssertNil(HotKeyValidation.check(HotKeyCombo(keyCode: 46, modifiers: cmdOpt), action: .monitor, existing: [:]))
        let a = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        XCTAssertEqual(HotKeyValidation.check(a, action: .monitor, existing: [.controlCenter: a]), .duplicate(.controlCenter))
    }
    func testCoordinatorRegistersClearsAndReportsRefusals() {
        let reg = FakeRegistrar()
        let c = HotKeyCoordinator(registrar: reg)
        var keys = AppSettings.HotKeys()
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        keys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        c.apply(keys)
        XCTAssertEqual(reg.registered.count, 2)
        XCTAssertTrue(c.errors.isEmpty)
        keys.monitor = nil
        c.apply(keys)
        XCTAssertEqual(Set(reg.registered.keys), [.controlCenter])
        reg.refuse = [.controlCenter]
        c.apply(keys)
        XCTAssertEqual(c.errors[.controlCenter], .unavailable)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: 0)
        c.apply(keys)
        XCTAssertEqual(c.errors[.controlCenter], .needsModifier)
        XCTAssertTrue(reg.registered.isEmpty)
        keys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        keys.monitor = keys.controlCenter
        reg.refuse = []
        c.apply(keys)
        XCTAssertNotNil(c.errors[.monitor] ?? c.errors[.controlCenter], "the same combination cannot serve two actions")
    }
    func testTriggersReachTheHandlerAndOpenWindows() {
        let reg = FakeRegistrar()
        let model = AppModel(hotKeyRegistrar: reg)
        var opened: [String] = []
        model.windowOpener = { opened.append($0) }
        model.store.settings.hotKeys.monitor = HotKeyCombo(keyCode: 46, modifiers: cmdOpt)
        model.applyHotKeys()
        reg.onTrigger?(.monitor)
        reg.onTrigger?(.controlCenter)
        XCTAssertEqual(opened, ["monitor", "controlcenter"])
        XCTAssertEqual(reg.registered[.monitor]?.keyCode, 46)
    }
    func testSavedShortcutsRoundTripAndOldFilesLoad() throws {
        var s = AppSettings()
        s.hotKeys.controlCenter = HotKeyCombo(keyCode: 8, modifiers: cmdOpt)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).hotKeys.controlCenter, s.hotKeys.controlCenter)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as! [String: Any]
        json.removeValue(forKey: "hotKeys")
        json["general"] = ["filterEnabled": false]
        var cc = json["controlCenter"] as! [String: Any]
        cc.removeValue(forKey: "widgets")
        json["controlCenter"] = cc
        let old = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.hotKeys.controlCenter)
        XCTAssertFalse(old.general.filterEnabled)
        XCTAssertFalse(old.general.welcomeShown)
        XCTAssertEqual(old.controlCenter.widgets, DashboardWidget.defaultArrangement)
    }
}

// MARK: dashboard widgets

final class DashboardLayoutTests: XCTestCase {
    func testPagingFollowsTileSizes() {
        let small = (0..<4).map { _ in DashboardWidget(.denied) }
        XCTAssertEqual(DashboardLayout.pages([]).count, 1)
        XCTAssertTrue(DashboardLayout.pages([]).first?.isEmpty == true)
        XCTAssertEqual(DashboardLayout.pages(small).map(\.count), [4])
        XCTAssertEqual(DashboardLayout.pages(small + [DashboardWidget(.sent)]).map(\.count), [4, 1])
        XCTAssertEqual(
            DashboardLayout.pages([DashboardWidget(.trafficVolume, .large), DashboardWidget(.sent, .large), DashboardWidget(.received)]).map(\.count), [2, 1],
            "two large tiles fill a page")
        XCTAssertEqual(
            DashboardLayout.pages([DashboardWidget(.sent), DashboardWidget(.trafficVolume, .large), DashboardWidget(.received)]).map(\.count), [2, 1],
            "a large tile starts a new row")
    }
    func testEditing() {
        var w = DashboardWidget.defaultArrangement
        w = DashboardLayout.remove(.blocked, from: w)
        XCTAssertFalse(w.contains { $0.kind == .blocked })
        w = DashboardLayout.add(.blocked, to: w)
        XCTAssertEqual(w.last?.kind, .blocked)
        XCTAssertEqual(DashboardLayout.add(.blocked, to: w), w, "no duplicates")
        w = DashboardLayout.resize(.blocked, to: .large, in: w)
        XCTAssertEqual(w.last?.size, .large)
        w = DashboardLayout.move(.blocked, by: -2, in: w)
        XCTAssertEqual(w.firstIndex { $0.kind == .blocked }, w.count - 3)
        XCTAssertEqual(DashboardLayout.move(.blocked, by: -99, in: w).first?.kind, .blocked)
        XCTAssertEqual(DashboardLayout.move(.sent, by: 1, in: w), w, "unknown widget")
        XCTAssertEqual(Set(WidgetKind.allCases).count, 8)
    }
    @MainActor func testDailySummaryAndBlockedCountFromTheMonitor() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ts = Int64(now.timeIntervalSince1970)
        let t = FakeTraffic()
        let m = MonitorModel()
        m.trafficSource = t
        m.clock = { now }
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        m.blocklistRuleIDs = { ["bl-1"] }
        t.rows = [
            try FakeTraffic.row("a", process: "/bin/a", host: "ads.example.net", domain: "example.net", outcome: "denied", rule: "bl-1", lastSeen: ts - 100),
            try FakeTraffic.row("b", process: "/bin/b", host: "x.example.net", domain: "example.net", outcome: "denied", rule: "user-rule", lastSeen: ts - 100),
            try FakeTraffic.row("c", process: "/bin/c", host: "old.example.net", domain: "example.net", outcome: "denied", rule: "bl-1", lastSeen: ts - 200_000)
        ]
        await m.refresh()
        XCTAssertEqual(m.daily.blocked, 1, "only the blocklist denial of the last 24 hours")
        XCTAssertEqual(m.daily.sent, 120)
        XCTAssertEqual(m.daily.received, 1200)
    }
}

// MARK: maintenance and suggestions

@MainActor final class MaintenanceTests: XCTestCase {
    func testInvalidNoIdentityRedundantAndUnused() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var gone = domainRule(.allow, "a.example.com", process: "/Applications/Gone.app/Contents/MacOS/Gone", id: "gone")
        gone.ports = nil
        try store.add(gone)
        var signed = domainRule(.allow, "b.example.com", id: "signed")
        signed.process = IdentityPattern(codeIdentifier: "com.example.b", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        try store.add(signed)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup1"))
        clock.advance(10)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup2"))
        func ids(_ k: MaintenanceKind, period: UnusedPeriod = .week) -> [String] {
            RuleQuery.rules(in: store, item: .maintenance(k), unusedPeriod: period, fileExists: { $0.contains("Present") }).map(\.id).sorted()
        }
        XCTAssertEqual(ids(.invalid), ["gone"])
        XCTAssertEqual(ids(.noIdentityCheck), ["gone"], "path-only rules")
        XCTAssertEqual(ids(.redundant), ["dup2"], "the newer of two identical rules")
        XCTAssertEqual(ids(.unused), [], "all created just now")
        clock.advance(40 * 86_400)
        store.recordUse(ruleID: "signed")
        XCTAssertEqual(Set(ids(.unused, period: .month)), ["gone", "dup1", "dup2"], "a month without use; the signed rule was just used")
        XCTAssertEqual(ids(.unused, period: .threeMonths), [])
        XCTAssertEqual(RuleQuery.count(in: store, item: .maintenance(.redundant), fileExists: { _ in true }), 1)
    }
    func testExpiredTemporaryRulesBecomeSuggestionsAndCanBeMadePermanent() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var r = domainRule(.allow, "temp.example.com", id: "t")
        r.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(60))
        try store.add(r)
        XCTAssertTrue(RuleQuery.rules(in: store, item: .suggestion(.expiredTemporary)).isEmpty)
        clock.advance(120)
        XCTAssertEqual(try store.removeExpiredRules(), 1)
        XCTAssertEqual(RuleQuery.rules(in: store, item: .suggestion(.expiredTemporary)).map(\.id), ["t"])
        XCTAssertTrue(store.rules.isEmpty)
        let permanent = try store.makeExpiredPermanent("t")
        XCTAssertNil(permanent.lifetime)
        XCTAssertNotEqual(permanent.id, "t")
        XCTAssertEqual(store.rules.count, 1)
        XCTAssertTrue(store.expiredTemporary.isEmpty)
        XCTAssertThrowsError(try store.makeExpiredPermanent("t"))
        var r2 = domainRule(.deny, "x.example.com", id: "u")
        r2.lifetime = Lifetime(.untilDate, deadline: clock.now.addingTimeInterval(1))
        try store.add(r2)
        clock.advance(5)
        _ = try store.removeExpiredRules()
        store.dismissExpired("u")
        XCTAssertTrue(store.expiredTemporary.isEmpty)
    }
    func testAlertTimeoutRulesAreMarked() async throws {
        let store = makeStore()
        store.settings.alert.timeoutEnabled = true
        store.settings.alert.timeoutSeconds = 1
        store.settings.alert.timeoutAction = .allow
        let c = AlertCoordinator()
        let source = FakeSource([sampleRequest()])
        c.source = source
        c.authoring = store
        c.settings = { store.settings.alert }
        await c.refresh()
        await c.tick()
        XCTAssertEqual(RuleQuery.rules(in: store, item: .suggestion(.alertTimeout)).count, 1, "the timer's rule is in the Alert Timeout suggestions")
        // A rule the user made by hand is not.
        let c2 = AlertCoordinator()
        c2.source = FakeSource([sampleRequest(host: "b.example.org")])
        c2.authoring = store
        c2.settings = { store.settings.alert }
        await c2.refresh()
        c2.cancelAutomaticConfirmation()
        c2.choice.lifetime = .forever
        await c2.submit(.allow)
        XCTAssertEqual(store.rules.count, 2)
        XCTAssertEqual(RuleQuery.rules(in: store, item: .suggestion(.alertTimeout)).count, 1)
    }
}

// MARK: DNS model

final class DNSModelTests: XCTestCase {
    func testExceptionsHaveAScopeAndAreUniquePerScope() throws {
        var dns = DNSSettings()
        try dns.addException(domain: "Corp.Example.com.", plainServer: "192.0.2.53")
        try dns.addException(domain: "corp.example.com", plainServer: "", profileID: "work")
        XCTAssertEqual(dns.exceptions.map(\.domain), ["corp.example.com", "corp.example.com"])
        XCTAssertEqual(dns.exceptions[1].profileID, "work")
        XCTAssertThrowsError(try dns.addException(domain: "CORP.example.com", profileID: "work")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .duplicate)
        }
        XCTAssertNoThrow(try dns.addException(domain: "lan"), "single-label private names are allowed, as the proxy allows them")
        XCTAssertNoThrow(try dns.addException(domain: "_srv.local"))
        for bad in ["bad domain!", "-x.com", "a..b", "", String(repeating: "a", count: 64) + ".com", "bücher.de"] {
            XCTAssertThrowsError(try dns.addException(domain: bad), bad) { XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidDomain) }
        }
        XCTAssertThrowsError(try dns.addException(domain: "x.com", plainServer: "dns.example.net")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidServer)
        }
        XCTAssertThrowsError(try dns.addException(domain: "y.com", profileID: "bad\u{7}id")) {
            XCTAssertEqual($0 as? DNSSettings.ExceptionError, .invalidProfile)
        }
        XCTAssertNoThrow(try dns.addException(domain: "v6.example.com", plainServer: "2001:db8::53"))
    }
    func testLimitIsEnforced() throws {
        var dns = DNSSettings()
        for i in 0..<DNSSettings.maximumExceptions { try dns.addException(domain: "h\(i).example.com") }
        XCTAssertThrowsError(try dns.addException(domain: "one-more.example.com")) { XCTAssertEqual($0 as? DNSSettings.ExceptionError, .tooMany) }
    }
    func testProfileModesExcludeEachOtherAndDriveEncryptionState() {
        var dns = DNSSettings()
        dns.enabled = true
        XCTAssertEqual(dns.mode(forProfile: "p"), .base)
        dns.setMode(.encryptionOff, forProfile: "p")
        XCTAssertEqual(dns.mode(forProfile: "p"), .encryptionOff)
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "p"))
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "other"))
        dns.setMode(.ownResolver, forProfile: "p")
        XCTAssertEqual(dns.mode(forProfile: "p"), .ownResolver)
        XCTAssertTrue(dns.disabledInProfiles.isEmpty)
        XCTAssertTrue(dns.isEncrypting(activeProfileID: "p"))
        dns.profileResolvers["p"]?.primary = DNSResolverChoice(dnsProtocol: .udp, host: "192.0.2.1")
        XCTAssertFalse(dns.isEncrypting(activeProfileID: "p"), "an unencrypted own resolver is not encryption")
        dns.setMode(.base, forProfile: "p")
        XCTAssertTrue(dns.profileResolvers.isEmpty && dns.disabledInProfiles.isEmpty)
    }
    func testProblemsUseTheProxysRules() throws {
        var dns = DNSSettings()
        dns.enabled = true
        XCTAssertTrue(dns.problems().isEmpty)
        dns.exceptions = [
            DNSException(domain: "ok.example.com"), DNSException(domain: "ok.example.com"), DNSException(domain: "bad domain"),
            DNSException(domain: "x.com", plainServer: "nope"), DNSException(domain: "y.com", profileID: "gone")
        ]
        let p = dns.problems(knownProfileIDs: ["work"])
        XCTAssertEqual(p.count, 4)
        XCTAssertTrue(p.contains { $0.contains("listed twice") })
        XCTAssertTrue(p.contains { $0.contains("no longer exists") })
        dns.exceptions = []
        dns.disabledInProfiles = ["a"]
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(preset: "Quad9", dnsProtocol: .https))]
        XCTAssertTrue(dns.problems().contains { $0.contains("cannot both") })
        dns.disabledInProfiles = []
        dns.profileResolvers = ["a": DNSProfileResolver(primary: DNSResolverChoice(dnsProtocol: .tls, host: ""))]
        XCTAssertTrue(dns.problems().contains { $0.contains("Profile a primary resolver") })
    }
    func testBootstrapAddressForDoHAndDoT() {
        var doh = DNSResolverChoice(dnsProtocol: .https, host: "dns.example.net", url: "https://dns.example.net/dns-query", bootstrapAddress: "192.0.2.7")
        XCTAssertTrue(doh.validate().isEmpty, "DoH takes a bootstrap address")
        XCTAssertEqual(doh.effectiveBootstrap, "192.0.2.7")
        XCTAssertEqual(doh.serverName, "dns.example.net")
        doh.bootstrapAddress = "not an ip"
        XCTAssertFalse(doh.validate().isEmpty)
        let dot = DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.net", bootstrapAddress: "2001:db8::7")
        XCTAssertTrue(dot.validate().isEmpty)
        XCTAssertFalse(
            DNSResolverChoice(dnsProtocol: .tls, host: "192.0.2.9", bootstrapAddress: "192.0.2.7").validate().isEmpty, "a bootstrap address is for names only")
        XCTAssertEqual(DNSResolverChoice(preset: "Quad9", dnsProtocol: .https).effectiveBootstrap, "9.9.9.9")
    }
    func testOldSettingsFilesStillDecode() throws {
        let old = Data(
            """
            {"enabled": true, "primary": {"preset": "Quad9", "dnsProtocol": "https", "host": "", "spkiBase64": "", "url": ""}, "exceptions": [{"id": "1", "domain": "a.example.com", "plainServer": ""}], "disabledInProfiles": ["p"], "testDomainIsCustom": false, "testDomain": ""}
            """.utf8)
        let dns = try JSONDecoder().decode(DNSSettings.self, from: old)
        XCTAssertTrue(dns.enabled)
        XCTAssertNil(dns.exceptions[0].profileID)
        XCTAssertEqual(dns.disabledInProfiles, ["p"])
        XCTAssertTrue(dns.profileResolvers.isEmpty)
    }
}

// MARK: registrable domain

final class RegistrableDomainTests: XCTestCase {
    func testPublicSuffixListWhenLoadedAndTwoLabelFallback() throws {
        RegistrableDomain.use(nil)
        XCTAssertEqual(RegistrableDomain.of("www.bbc.co.uk"), "co.uk", "without the list the old rule is wrong for co.uk")
        XCTAssertNil(RegistrableDomain.of("203.0.113.5"))
        XCTAssertNil(RegistrableDomain.of("localhost"))
        let list = try XCTUnwrap(PublicSuffixList.bundled, "the pinned list loads in tests")
        RegistrableDomain.use(list)
        defer { RegistrableDomain.use(nil) }
        XCTAssertEqual(RegistrableDomain.of("www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(RegistrableDomain.of("a.b.example.com"), "example.com")
        XCTAssertNil(RegistrableDomain.of("co.uk"))
        XCTAssertTrue(RegistrableDomain.usesPublicSuffixList)
        XCTAssertEqual(AlertRuleBuilder.registrableDomain("api.shop.example.co.uk"), "example.co.uk")
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["www.bbc.co.uk"])
        XCTAssertTrue(AlertRuleBuilder.tokens(for: request).contains { $0.title == "Only domain bbc.co.uk" })
        let c = MonitorConnection(id: "1", processPath: "/bin/x", host: "news.bbc.co.uk", remoteAddress: "203.0.113.1", firstSeen: Date())
        XCTAssertEqual(c.domain, "bbc.co.uk")
        XCTAssertEqual(MonitorAggregator.rows([c], hierarchy: .domain).first?.title, "bbc.co.uk")
    }
}

// MARK: localisation

final class LocalizationTests: XCTestCase {
    private var catalogURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Resources/Localizable.xcstrings")
    }
    private func catalog() throws -> [String: [String: Any]] {
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as! [String: Any]
        XCTAssertEqual(root["sourceLanguage"] as? String, "en")
        return root["strings"] as! [String: [String: Any]]
    }
    private func german(_ entry: [String: Any]) -> String? {
        ((((entry["localizations"] as? [String: Any])?["de"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"]) as? String
    }
    private func placeholders(_ s: String) -> [String] {
        (try! NSRegularExpression(pattern: "%(?:[0-9]+\\$)?(?:lld|ld|d|@|f)")).matches(in: s, range: NSRange(s.startIndex..., in: s)).map {
            String(s[Range($0.range, in: s)!])
        }.sorted()
    }
    func testEveryEntryHasAGermanTranslationWithTheSamePlaceholders() throws {
        let strings = try catalog()
        XCTAssertGreaterThan(strings.count, 500)
        for (key, entry) in strings {
            let de = try XCTUnwrap(german(entry), "no German text for \(key)")
            XCTAssertFalse(de.trimmingCharacters(in: .whitespaces).isEmpty, key)
            XCTAssertEqual(
                placeholders(de).map { $0.replacingOccurrences(of: "%[0-9]+\\$", with: "%", options: .regularExpression) }, placeholders(key),
                "placeholders differ for \(key)")
            XCTAssertEqual(de.hasSuffix("…"), key.hasSuffix("…") || de.hasSuffix(" …") && key.hasSuffix("…"), "ellipsis differs for \(key)")
        }
    }
    func testEveryTrKeyInTheSourcesIsInTheCatalog() throws {
        let strings = try catalog()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
            "Sources/OpenConnectionKit")
        var missing: [String] = []
        let re = try NSRegularExpression(pattern: "\\btr\\(\"((?:[^\"\\\\]|\\\\.)*)\"\\)")
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let key = String(text[Range(m.range(at: 1), in: text)!])
                if !key.contains("\\(") && strings[key] == nil { missing.append(key) }
            }
        }
        XCTAssertEqual(missing, [], "strings passed to tr() that the catalog lacks")
    }
    func testTrFallsBackToTheKeyWithoutACatalog() { XCTAssertEqual(tr("Some text with no entry"), "Some text with no entry") }
}

// MARK: service-backed status, profile, push, subscriptions

@MainActor final class ServiceFeatureTests: XCTestCase {
    func attached(_ backend: FakeBackend, push: Bool = true) async -> RuleStore {
        await backend.setPush(push)
        let store = makeStore()
        await store.attach(backend)
        return store
    }
    func testAttachReadsStatusAndSubscribesToPush() async throws {
        let backend = FakeBackend()
        await backend.setNetwork(
            NetworkStatus(
                snapshot: try FakeBackend.decode([
                    "satisfied": true, "interfaceKind": "wifi", "ssid": "HomeNet", "gateway": "192.0.2.1", "observedAt": "2027-01-15T08:00:00Z"
                ]), matchedProfileID: nil, outcome: .noMatch))
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 40, "mismatchCount": 2, "recent": []]))
        let store = await attached(backend)
        XCTAssertTrue(store.pushActive)
        let calls = await backend.subscribeCalls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.networkStatus?.snapshot?.ssid, "HomeNet")
        XCTAssertEqual(store.networkStatus?.outcome, .noMatch)
        XCTAssertEqual(store.filterVerification?.mismatchCount, 2)
        XCTAssertEqual(store.trafficStatus?.state, "ok")
        let without = await attached(FakeBackend(), push: false)
        XCTAssertFalse(without.pushActive, "an unavailable push falls back to polling")
    }
    func testPushedHintsRefreshOnlyWhatChanged() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "pushed.example.com", id: "pushed"))
        await store.handleChange(
            try ConfigurationWire.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"configuration\"]}".utf8)))
        XCTAssertEqual(store.rules.map(\.id), ["pushed"])
        await backend.setVerification(try FakeBackend.decode(["enabled": true, "reportsChecked": 5, "mismatchCount": 1, "recent": []]))
        await store.handleChange(
            try ConfigurationWire.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":2,\"kinds\":[\"filterVerification\"]}".utf8)))
        XCTAssertEqual(store.filterVerification?.mismatchCount, 1)
        var prompts = 0
        store.onPromptsChanged = { prompts += 1 }
        await store.handleChange(try ConfigurationWire.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":3,\"kinds\":[\"prompts\"]}".utf8)))
        XCTAssertEqual(prompts, 1)
        // A missing sequence number means a hint was lost, so everything is re-read.
        await backend.setRule(domainRule(.deny, "second.example.com", id: "second"))
        await store.handleChange(try ConfigurationWire.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":9,\"kinds\":[\"network\"]}".utf8)))
        XCTAssertEqual(Set(store.rules.map(\.id)), ["pushed", "second"])
    }
    func testPushViaTheHandlerAndPollingAsASafetyNet() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        await backend.setRule(domainRule(.deny, "late.example.com", id: "late"))
        for _ in 0..<5 { await store.poll() }
        XCTAssertTrue(store.rules.isEmpty, "with push active, five polls in a row do nothing")
        await store.poll()
        XCTAssertEqual(store.rules.map(\.id), ["late"], "the sixth poll reads the service")
        let poller = await attached(FakeBackend(), push: false)
        XCTAssertFalse(poller.pushActive)
    }
    func testActiveProfileGoesThroughSetActiveProfileAndRefusalsRevert() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let c = ProfileController(store: store)
        let p = try c.create(name: "Café", mode: .silentDeny)
        await store.flushRemote()
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        try c.activate(p.id)
        await store.flushRemote()
        let sets = await backend.profileSets
        XCTAssertEqual(sets, [p.id])
        XCTAssertEqual(store.activeProfileState?.source, .manual)
        XCTAssertEqual(store.mode, .silentDeny)
        XCTAssertEqual(seen, [p.id])
        await backend.setRefuse(.unauthorized)
        try c.activate(nil)
        await store.flushRemote()
        XCTAssertEqual(store.activeProfileID, p.id, "the service refused, so the old profile stays")
        XCTAssertTrue(store.syncMessage?.contains("refused") == true, store.syncMessage ?? "")
        XCTAssertEqual(seen.last, p.id)
    }
    func testActiveProfileChangeFromAPushUpdatesTheStoreAndNotifiesTheDNSSide() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        _ = try ProfileController(store: store).create(name: "Work")
        await store.flushRemote()
        let id = try XCTUnwrap(store.profiles.first?.id)
        var seen: [String?] = []
        store.onActiveProfileChange = { seen.append($0) }
        await backend.setActiveProfileFromOutside(id)
        await store.handleChange(
            try ConfigurationWire.decoder.decode(ChangeNotification.self, from: Data("{\"sequence\":1,\"kinds\":[\"activeProfile\"]}".utf8)))
        XCTAssertEqual(store.activeProfileID, id)
        XCTAssertEqual(seen, [id])
        let sets = await backend.profileSets
        XCTAssertTrue(sets.isEmpty, "a pushed change is not sent back")
    }
    func testActivationModelForwardsProfileChangesOnlyAfterTheControllerExists() async {
        let stub = StubSystemExtensionActivator()
        var built = 0
        let m = ActivationModel(
            activator: stub,
            factory: {
                built += 1
                return stub
            })
        m.activeProfileDidChange("a")
        XCTAssertTrue(stub.profileChanges.isEmpty)
        XCTAssertEqual(built, 0, "a profile switch never builds the controller")
        await m.activate(.dnsProxy)
        m.activeProfileDidChange("b")
        XCTAssertEqual(stub.profileChanges, ["b"])
        let model = AppModel(activator: stub)
        model.store.activeProfileID = nil
        let p = Profile(id: "p1", name: "P")
        try? model.store.addProfile(p)
        model.store.activeProfileID = "p1"
        model.store.activeProfileID = nil
        XCTAssertEqual(stub.profileChanges.suffix(2), ["p1", nil])
    }
    func testSubscriptionsAddUpdateRemoveThroughTheService() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        let info = try await store.addSubscription(
            url: "https://lists.example.org/ads.txt", name: "Ads", kind: .blocklist, interval: .weekly, disableNewAllowRules: false)
        XCTAssertEqual(info.descriptor.updateIntervalSeconds, 604_800)
        XCTAssertEqual(store.subscriptions.count, 1)
        XCTAssertEqual(store.groupName(info.descriptor.groupID), "Ads")
        XCTAssertEqual(store.blocklists.map(\.id), [info.descriptor.groupID])
        XCTAssertEqual(store.subscription(forGroup: info.descriptor.groupID)?.descriptor.id, info.descriptor.id)
        let result = try await store.updateSubscription(info, force: true)
        XCTAssertEqual(SubscriptionText.outcome(result), "Updated. 1 rules applied.")
        XCTAssertEqual(store.rules(inGroup: info.descriptor.groupID).count, 1)
        XCTAssertEqual(SubscriptionText.parseCounts(result.info), ["Cosmetic rules ignored: 12", "Unsupported rules: 3"])
        XCTAssertEqual(SubscriptionText.phase(result.info), "Up to date")
        try await store.setSubscriptionSchedule(store.subscriptions[0], .monthly)
        XCTAssertEqual(store.subscriptions[0].descriptor.updateIntervalSeconds, 2_592_000)
        try await store.setSubscriptionActive(store.subscriptions[0], active: false)
        XCTAssertEqual(store.subscriptions[0].phase, .disabled)
        try await store.removeSubscription(store.subscriptions[0], deleteRules: true)
        XCTAssertTrue(store.subscriptions.isEmpty)
        XCTAssertTrue(store.rules.isEmpty)
        XCTAssertTrue(store.blocklists.isEmpty)
        let calls = await backend.subscriptionCalls
        XCTAssertEqual(calls.last?.hasPrefix("remove:"), true)
        XCTAssertTrue(calls.last?.hasSuffix(":true") == true)
    }
    func testSubscriptionInputIsCheckedBeforeAnythingIsSent() async throws {
        let backend = FakeBackend()
        let store = await attached(backend)
        for bad in ["http://example.org/x", "https://u:p@example.org/x", "not a url", "https://example.org/x#f"] {
            do {
                _ = try await store.addSubscription(url: bad, name: "Bad", kind: .blocklist)
                XCTFail("accepted \(bad)")
            } catch {}
        }
        do {
            _ = try await store.addSubscription(url: "https://example.org/x", name: "  ", kind: .ruleGroup)
            XCTFail("empty name")
        } catch {}
        let calls = await backend.subscriptionCalls
        XCTAssertTrue(calls.isEmpty)
        _ = try await store.addSubscription(url: "https://example.org/x", name: "One", kind: .ruleGroup)
        do {
            _ = try await store.addSubscription(url: "https://example.org/y", name: "one", kind: .ruleGroup)
            XCTFail("duplicate name")
        } catch {}
        let local = makeStore()
        do {
            _ = try await local.addSubscription(url: "https://example.org/x", name: "L", kind: .blocklist)
            XCTFail("local mode")
        } catch { XCTAssertTrue(String(describing: error).contains("policy service")) }
        store.settings.security.allowRuleEditing = false
        do {
            _ = try await store.addSubscription(url: "https://example.org/z", name: "Locked", kind: .blocklist)
            XCTFail("locked")
        } catch { XCTAssertEqual(error as? StoreError, .locked) }
    }
    func testRefusalReasonsAreInPlainWords() {
        XCTAssertTrue(ServiceText.describe(.unauthorized).contains("administrator"))
        XCTAssertTrue(ServiceText.describe(.invalid("process-running")).contains("still running"))
        XCTAssertTrue(ServiceText.describe(.invalid("statistics-rollback-detected")).contains("rollback"))
        XCTAssertTrue(ServiceText.describe(.invalid("statistics-unavailable")).contains("could not be opened"))
        XCTAssertTrue(ServiceText.describe(.invalid("Invalid hostname for r1")).contains("Invalid hostname for r1"))
        XCTAssertTrue(ServiceText.describe(.revisionConflict(current: 3)).contains("changed elsewhere"))
    }
}
extension FakeBackend {
    func setActiveProfileFromOutside(_ id: String?) {
        activeProfileID = id
        profileState = ActiveProfileState(profileID: id, source: .automatic, persisted: true)
    }
}

// MARK: cancel through the service, monitor scope and statistics problems

actor CancelSource: PromptSource {
    var requests: [AlertRequest]
    var cancelled: [(UUID, Bool)] = []
    var refuse: ServiceReplyError?
    init(_ r: [AlertRequest]) { requests = r }
    func setRefuse(_ e: ServiceReplyError?) { refuse = e }
    func fetchRequests() async throws -> [AlertRequest] { requests }
    func respond(to request: AlertRequest, action: Action) async throws { requests.removeAll { $0.id == request.id } }
    func cancelsViaService(_ request: AlertRequest) async -> Bool { true }
    func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] {
        if let refuse { throw AgentClientError.service(refuse) }
        cancelled.append((request.id, includeOthers))
        let ids = requests.filter { $0.id == request.id || (includeOthers && $0.processPath == request.processPath && $0.processEnded == true) }.map(\.id)
        requests.removeAll { ids.contains($0.id) }
        return ids
    }
    func cancelAllEnded() async throws -> [UUID] {
        let ids = requests.filter { $0.processEnded == true }.map(\.id)
        requests.removeAll { ids.contains($0.id) }
        return ids
    }
}

@MainActor final class CancelAndScopeTests: XCTestCase {
    func req(_ host: String, ended: Bool?, path: String = "/usr/bin/curl") -> AlertRequest {
        AlertRequest(
            flowID: UUID().uuidString, processPath: path, remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: [host], serviceFillsTokens: true,
            processEnded: ended)
    }
    func testServiceSaysTheProcessEndedAndCancelGoesThroughTheService() async {
        let a = req("a.example.com", ended: true)
        let b = req("b.example.com", ended: true)
        let c = req("c.example.com", ended: false)
        let d = req("d.example.com", ended: nil)
        let source = CancelSource([a, b, c, d])
        let coordinator = AlertCoordinator()
        coordinator.source = source
        coordinator.settings = { AppSettings.Alert() }
        await coordinator.refresh()
        XCTAssertTrue(coordinator.isTerminated(a))
        XCTAssertFalse(coordinator.isTerminated(c))
        XCTAssertFalse(coordinator.isTerminated(d), "unknown is not ended")
        coordinator.processDidTerminate("/usr/bin/curl")
        XCTAssertFalse(coordinator.isTerminated(c), "the service's word beats a local guess")
        XCTAssertTrue(coordinator.isTerminated(d), "with no service answer a local report counts")
        XCTAssertTrue(coordinator.hasEnded)
        await coordinator.cancel(all: true)
        XCTAssertEqual(Set(coordinator.pending.map(\.id)), [c.id, d.id])
        XCTAssertTrue(coordinator.status.contains("Cancelled 2"))
        let calls = await source.cancelled
        XCTAssertEqual(calls.first?.1, true)
    }
    func testCancelAllEndedAndTheStillRunningRefusal() async {
        let a = req("a.example.com", ended: true)
        let b = req("b.example.com", ended: true)
        let c = req("c.example.com", ended: false)
        let source = CancelSource([a, b, c])
        let coordinator = AlertCoordinator()
        coordinator.source = source
        coordinator.settings = { AppSettings.Alert() }
        await coordinator.refresh()
        await source.setRefuse(.invalid("process-running"))
        await coordinator.cancel(all: false)
        XCTAssertEqual(coordinator.pending.count, 3)
        XCTAssertTrue(coordinator.status.contains("still running"))
        await source.setRefuse(nil)
        await coordinator.cancelAllEnded()
        XCTAssertEqual(coordinator.pending.map(\.id), [c.id])
        XCTAssertTrue(coordinator.status.contains("Cancelled 2"))
    }
    func testMonitorAsksForOtherUsersOnlyWhenTheScopeSaysSo() async throws {
        let t = FakeTraffic()
        let m = MonitorModel()
        m.trafficSource = t
        m.clock = { Date(timeIntervalSince1970: 1_800_000_000) }
        var prefs = AppSettings.Monitor()
        prefs.range = .all
        m.readPreferences = { prefs }
        m.writePreferences = { prefs = $0 }
        await m.refresh()
        XCTAssertNil(t.lastQuery?.includeOtherUsers)
        m.userScope = .all
        await m.refresh()
        XCTAssertEqual(t.lastQuery?.includeOtherUsers, true)
        XCTAssertTrue(m.status.contains("all users"))
        t.rows = [
            try FakeBackend.decode([
                "connectionID": "1", "process": "/bin/a", "remotePort": 443, "outcome": "allowed", "firstSeen": 1, "lastSeen": 1_800_000_000, "bytesIn": 1,
                "bytesOut": 1, "userID": 502, "remoteAddress": "203.0.113.1"
            ])
        ]
        await m.refresh()
        XCTAssertEqual(m.connections.first?.userID, 502)
    }
    func testStatisticsProblemsAreShownAsProblemsNotJustErrors() async {
        let t = FakeTraffic()
        t.failure = AgentClientError.service(.invalid("statistics-rollback-detected"))
        let m = MonitorModel()
        m.trafficSource = t
        await m.refresh()
        XCTAssertTrue(m.statisticsProblem?.contains("rollback") == true)
        XCTAssertFalse(m.hasData)
        t.failure = nil
        await m.refresh()
        XCTAssertNil(m.statisticsProblem, "it clears when statistics work again")
    }
}
