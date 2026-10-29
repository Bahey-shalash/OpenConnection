import XCTest
import Foundation
import DNSResolver
import PortsTestSupport
@testable import DNSProxyCore
@testable import FilterPlatform

private func endpoint(_ kind: ResolverProtocol, _ host: String, name: String? = nil) -> ResolverEndpoint {
    try! ResolverEndpoint(kind: kind, host: host, serverName: name)
}
private let encryptedPrimary = try! ResolverEndpoint(kind: .tls, host: "192.0.2.10", serverName: "dot.example")
private let encryptedSecondary = try! ResolverEndpoint(kind: .tls, host: "192.0.2.11", serverName: "dot2.example")
private let workPrimary = try! ResolverEndpoint(
    kind: .https, host: "doh.work.example", url: URL(string: "https://doh.work.example/dns-query")!, bootstrapAddress: "192.0.2.77")
private let systemA = endpoint(.udp, "198.51.100.1")
private let systemB = endpoint(.udp, "198.51.100.2")

private func rule(_ domain: String, server: String? = nil, profile: String? = nil) -> DNSExceptionRule {
    try! DNSExceptionRule(domain: domain, server: server, profile: profile)
}
private func dom(_ text: String) -> DNSDomain { DNSDomain(text)! }

final class DNSRoutingTableTests: XCTestCase {
    private let base = DNSRouteTarget.encrypted(primary: encryptedPrimary, secondary: encryptedSecondary)

    func testDomainNormalisationAndSubdomainMatching() {
        XCTAssertEqual(DNSDomain("Example.COM.")?.description, "example.com")
        XCTAssertEqual(DNSDomain("lan")?.labels, ["lan"], "single-label private suffixes are allowed")
        for bad in ["", ".", "a..b", "-a.com", "a-.com", "bad host.com", "ünï.example", String(repeating: "a", count: 64) + ".com", "*.example.com"] {
            XCTAssertNil(DNSDomain(bad), bad)
        }
        let zone = dom("example.com")
        XCTAssertTrue(zone.covers(dom("example.com")))
        XCTAssertTrue(zone.covers(dom("a.b.example.com")))
        XCTAssertFalse(zone.covers(dom("notexample.com")), "matching is on label boundaries")
        XCTAssertFalse(zone.covers(dom("com")))
        XCTAssertFalse(zone.covers(dom("example.com.evil.test")))
        XCTAssertEqual(
            DNSDomain(wireLabels: [Data("WwW".utf8), Data("EXAMPLE".utf8), Data("com".utf8)]).description, "www.example.com", "0x20 casing is folded")
    }

    func testExceptionRuleValidation() {
        XCTAssertThrowsError(try DNSExceptionRule(domain: "bad domain")) { XCTAssertEqual($0 as? DNSExceptionRule.RuleError, .invalidDomain) }
        for server in ["dns.example", "300.1.1.1", "", "1.2.3.4:53"] {
            XCTAssertThrowsError(try DNSExceptionRule(domain: "a.example", server: server), server) {
                XCTAssertEqual($0 as? DNSExceptionRule.RuleError, .invalidServer)
            }
        }
        XCTAssertThrowsError(try DNSExceptionRule(domain: "a.example", profile: "")) { XCTAssertEqual($0 as? DNSExceptionRule.RuleError, .invalidProfile) }
        XCTAssertEqual(try DNSExceptionRule(domain: "a.example", server: "2001:db8::53").server?.kind, .udp)
    }

    func testBaseRouteWhenNothingMatches() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example")])
        XCTAssertEqual(table.decide(name: dom("www.example.com"), activeProfile: nil), DNSRouteDecision(target: base, reason: .base))
    }

    func testExceptionWithoutServerGoesToSystemAndWithServerToThatServer() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example"), rule("lab.example", server: "192.0.2.53")])
        XCTAssertEqual(
            table.decide(name: dom("intranet.corp.example"), activeProfile: nil),
            DNSRouteDecision(target: .system, reason: .exception(domain: "corp.example", profile: nil)))
        XCTAssertEqual(table.decide(name: dom("host.lab.example"), activeProfile: nil).target, .plain(endpoint(.udp, "192.0.2.53")))
    }

    func testLongestMatchingDomainWinsThenProfileSpecificBeatsAllProfiles() {
        let table = DNSRoutingTable(
            base: base,
            exceptions: [
                rule("example.com"), rule("deep.example.com", server: "192.0.2.1"), rule("example.com", server: "192.0.2.2", profile: "work")
            ])
        XCTAssertEqual(
            table.decide(name: dom("a.deep.example.com"), activeProfile: "work").target, .plain(endpoint(.udp, "192.0.2.1")),
            "more specific domain wins even over a profile-specific one")
        XCTAssertEqual(
            table.decide(name: dom("x.example.com"), activeProfile: "work").target, .plain(endpoint(.udp, "192.0.2.2")), "same domain: profile-specific wins")
        XCTAssertEqual(table.decide(name: dom("x.example.com"), activeProfile: "home").target, .system)
        XCTAssertEqual(table.decide(name: dom("x.example.com"), activeProfile: nil).target, .system)
    }

    func testProfileScopedExceptionIsIgnoredWhileAnotherProfileIsActive() {
        let table = DNSRoutingTable(base: base, exceptions: [rule("corp.example", profile: "work")])
        XCTAssertEqual(table.decide(name: dom("a.corp.example"), activeProfile: "work").target, .system)
        XCTAssertEqual(table.decide(name: dom("a.corp.example"), activeProfile: "home").reason, .base)
        XCTAssertEqual(table.decide(name: dom("a.corp.example"), activeProfile: nil).reason, .base)
    }

    func testProfileOverridesApplyOnlyToTheActiveProfileAndExceptionsBeatThem() {
        let table = DNSRoutingTable(
            base: base, exceptions: [rule("vpn.example", server: "192.0.2.9")],
            profiles: ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: nil)])
        XCTAssertEqual(table.decide(name: dom("www.example.com"), activeProfile: "travel"), DNSRouteDecision(target: .system, reason: .profile("travel")))
        XCTAssertEqual(
            table.decide(name: dom("www.example.com"), activeProfile: "work"),
            DNSRouteDecision(target: .encrypted(primary: workPrimary, secondary: nil), reason: .profile("work")))
        XCTAssertEqual(table.decide(name: dom("www.example.com"), activeProfile: "home").reason, .base)
        XCTAssertEqual(table.decide(name: dom("www.example.com"), activeProfile: nil).reason, .base)
        XCTAssertEqual(
            table.decide(name: dom("a.vpn.example"), activeProfile: "travel").target, .plain(endpoint(.udp, "192.0.2.9")),
            "an exception still applies while encryption is off")
    }
}

final class DNSRoutedUpstreamTests: XCTestCase {
    /// Records which resolvers each query was sent to and answers with an address derived from the primary.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(name: String, primary: ResolverEndpoint, secondary: ResolverEndpoint?)] = []
        var factoryCalls = 0
        func add(_ name: String, _ primary: ResolverEndpoint, _ secondary: ResolverEndpoint?) {
            lock.lock()
            items.append((name, primary, secondary))
            lock.unlock()
        }
        var entries: [(name: String, primary: ResolverEndpoint, secondary: ResolverEndpoint?)] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
        func count() {
            lock.lock()
            factoryCalls += 1
            lock.unlock()
        }
    }
    struct EchoUpstream: DNSUpstream {
        let primary: ResolverEndpoint, secondary: ResolverEndpoint?, log: Log
        func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
            log.add(DNSNameFixture.firstQuestionName(query), primary, secondary)
            return DNSUpstreamAnswer(response: DNS.response(to: query, answers: [DNS.a(DNSNameFixture.firstQuestionName(query), 7)]), endpoint: primary)
        }
    }
    private func make(_ table: DNSRoutingTable, profile: String? = nil, system: DNSRoutedUpstream.SystemResolvers? = (systemA, systemB)) -> (
        DNSRoutedUpstream, DNSQueryHandler, Log
    ) {
        let log = Log()
        let router = DNSRoutedUpstream(table: table, activeProfile: profile, systemResolvers: system) { primary, secondary in
            log.count()
            return EchoUpstream(primary: primary, secondary: secondary, log: log)
        }
        return (router, DNSQueryHandler(upstream: router), log)
    }
    private func ask(_ handler: DNSQueryHandler, _ host: String) async -> Data? { await handler.handle(DNS.query(host), channel: .stream, appAuditToken: nil) }
    private let base = DNSRouteTarget.encrypted(primary: encryptedPrimary, secondary: encryptedSecondary)

    func testQueriesAreRoutedPerNameAndAnsweredNormally() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example"), rule("lab.example", server: "192.0.2.53")]))
        for host in ["www.example.com", "Intranet.CORP.example", "box.lab.example"] {
            let answer = await ask(handler, host)
            XCTAssertEqual(DNS.rcode(try XCTUnwrap(answer)), 0, host)
        }
        let entries = log.entries
        XCTAssertEqual(entries.map(\.primary), [encryptedPrimary, systemA, endpoint(.udp, "192.0.2.53")])
        XCTAssertEqual(entries[0].secondary, encryptedSecondary, "the base route keeps its secondary")
        XCTAssertEqual(entries[1].secondary, systemB, "system route uses the OS's second server as secondary")
        XCTAssertNil(entries[2].secondary, "an exception's server is used alone")
        XCTAssertEqual(router.statistics, DNSRoutingStatisticsSnapshot(base: 1, profile: 0, exception: 2, systemUnavailable: 0))
    }

    func testProfileSwitchChangesTheRouteOfLaterQueriesOnly() async throws {
        let table = DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: nil)])
        let (router, handler, log) = make(table)
        _ = await ask(handler, "one.example")
        router.setActiveProfile("travel")
        _ = await ask(handler, "two.example")
        router.setActiveProfile("work")
        _ = await ask(handler, "three.example")
        router.setActiveProfile("unknown")
        _ = await ask(handler, "four.example")
        router.setActiveProfile(nil)
        _ = await ask(handler, "five.example")
        XCTAssertEqual(log.entries.map(\.primary), [encryptedPrimary, systemA, workPrimary, encryptedPrimary, encryptedPrimary])
        XCTAssertEqual(router.statistics.profile, 2)
        XCTAssertEqual(router.statistics.base, 3)
    }

    func testStartingActiveProfileComesFromTheSettingsSnapshot() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff]), profile: "travel")
        _ = await ask(handler, "www.example")
        XCTAssertEqual(log.entries.map(\.primary), [systemA])
    }

    func testNoSystemResolverMeansServfailNeverTheEncryptedResolver() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]), system: nil)
        let failed = await ask(handler, "intranet.corp.example")
        XCTAssertEqual(DNS.rcode(try XCTUnwrap(failed)), 2, "SERVFAIL")
        XCTAssertTrue(log.entries.isEmpty, "a private name must not be sent to the public resolver")
        XCTAssertEqual(router.statistics.systemUnavailable, 1)
        // Ordinary names still resolve, and the system route recovers when the OS reports resolvers again.
        let ordinary = await ask(handler, "www.example.com")
        XCTAssertEqual(DNS.rcode(try XCTUnwrap(ordinary)), 0)
        router.setSystemResolvers((systemA, nil))
        let recovered = await ask(handler, "intranet.corp.example")
        XCTAssertEqual(DNS.rcode(try XCTUnwrap(recovered)), 0)
        XCTAssertEqual(log.entries.map(\.primary), [encryptedPrimary, systemA])
    }

    func testSystemResolverChangesAreFollowed() async throws {
        let (router, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]))
        _ = await ask(handler, "a.corp.example")
        router.setSystemResolvers((systemB, nil))
        _ = await ask(handler, "b.corp.example")
        XCTAssertEqual(log.entries.map(\.primary), [systemA, systemB])
    }

    func testUpstreamsAreBuiltOncePerRoute() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: base, exceptions: [rule("corp.example")]))
        for _ in 0..<5 {
            _ = await ask(handler, "a.example")
            _ = await ask(handler, "b.corp.example")
        }
        XCTAssertEqual(log.factoryCalls, 2)
    }

    func testEmptyTableAndSystemBaseWork() async throws {
        let (_, handler, log) = make(DNSRoutingTable(base: .system))
        _ = await ask(handler, "www.example.com")
        XCTAssertEqual(log.entries.map(\.primary), [systemA])
    }

    func testConcurrentQueriesDuringProfileFlipsAllGetAnAnswer() async throws {
        let (router, handler, _) = make(DNSRoutingTable(base: base, profiles: ["travel": .encryptionOff]))
        await withTaskGroup(of: UInt16?.self) { group in
            for index in 0..<60 {
                group.addTask {
                    if index % 7 == 0 { router.setActiveProfile(index % 2 == 0 ? "travel" : nil) }
                    return (await handler.handle(DNS.query("h\(index).example"), channel: .stream, appAuditToken: nil)).map(DNS.rcode)
                }
            }
            for await rcode in group { XCTAssertEqual(rcode, 0) }
        }
    }
}

final class DNSActiveProfileWatcherTests: XCTestCase {
    actor Script: DNSActiveProfileSource {
        var results: [Result<String?, Error>]
        init(_ results: [Result<String?, Error>]) { self.results = results }
        func currentActiveProfile() async throws -> String? { results.isEmpty ? nil : try results.removeFirst().get() }
    }
    func testWatcherAppliesChangesAndKeepsTheLastProfileWhenTheSourceFails() async {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "home", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let watcher = DNSActiveProfileWatcher(
            source: Script([.success("home"), .success("work"), .failure(DNSRoutingError.noSystemResolver), .success(nil)]), router: router)
        let steps = [await watcher.refresh(), await watcher.refresh(), await watcher.refresh()]
        XCTAssertEqual(steps, [false, true, false])
        XCTAssertEqual(router.activeProfile, "work", "a failing source leaves the profile alone")
        let cleared = await watcher.refresh()
        XCTAssertTrue(cleared)
        XCTAssertNil(router.activeProfile)
    }
    func testBackgroundPollingStartsAndStops() async throws {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: nil, systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let clock = ManualClock()
        // The script answers "work" once and then nothing, so a poll that ran after the stop would clear the profile again.
        let watcher = DNSActiveProfileWatcher(source: Script([.success("work")]), router: router, interval: 0.02, clock: clock)
        watcher.start()
        watcher.start()
        await until("the first poll applies the profile") { router.activeProfile == "work" }
        await clock.waitForSleepers(1)
        watcher.stop()
        await until("the loop ends") { clock.sleeperCount == 0 }
        clock.advance(by: 1)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(router.activeProfile, "work", "no poll after the stop")
    }
}

final class DNSExceptionSettingsTests: XCTestCase {
    private func settings() throws -> DNSProxySettings {
        var settings = DNSProxySettings(source: .explicit(primary: encryptedPrimary, secondary: encryptedSecondary))
        settings.exceptions = [rule("corp.example"), rule("lab.example", server: "192.0.2.53"), rule("corp.example", server: "2001:db8::53", profile: "work")]
        settings.profiles = ["travel": .encryptionOff, "work": .resolver(primary: workPrimary, secondary: encryptedSecondary)]
        settings.activeProfile = "work"
        return settings
    }
    func testExceptionsProfilesAndBootstrapRoundTripThroughAPropertyList() throws {
        let original = try settings()
        let data = try PropertyListSerialization.data(fromPropertyList: original.dictionary(), format: .binary, options: 0)
        let decoded = try DNSProxySettings(dictionary: PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.profiles["work"], .resolver(primary: workPrimary, secondary: encryptedSecondary))
        XCTAssertEqual(
            decoded.routingTable.decide(name: dom("x.corp.example"), activeProfile: decoded.activeProfile).target, .plain(endpoint(.udp, "2001:db8::53")))
        // Settings without these keys stay valid and behave as before.
        XCTAssertEqual(try DNSProxySettings(dictionary: DNSProxySettings(source: .system).dictionary()).routingTable, DNSRoutingTable(base: .system))
    }
    func testStrictValidationOfExceptionAndProfileKeys() throws {
        let good = try settings().dictionary()
        func mutated(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var copy = good
            change(&copy)
            return copy
        }
        let bad: [(String, [String: Any])] = [
            ("exceptions not a list", mutated { $0["exceptions"] = "corp.example" }),
            ("exception without domain", mutated { $0["exceptions"] = [["server": "192.0.2.1"]] }),
            ("exception unknown key", mutated { $0["exceptions"] = [["domain": "a.example", "regex": ".*"]] }),
            ("exception bad domain", mutated { $0["exceptions"] = [["domain": "bad domain"]] }),
            ("exception server is a name", mutated { $0["exceptions"] = [["domain": "a.example", "server": "dns.example"]] }),
            ("exception server not a string", mutated { $0["exceptions"] = [["domain": "a.example", "server": 5]] }),
            ("exception profile empty", mutated { $0["exceptions"] = [["domain": "a.example", "profile": ""]] }),
            ("duplicate exception", mutated { $0["exceptions"] = [["domain": "a.example"], ["domain": "A.example."]] }),
            ("too many exceptions", mutated { $0["exceptions"] = (0...DNSProxySettings.maximumExceptions).map { ["domain": "d\($0).example"] } }),
            ("profile unknown mode", mutated { $0["profiles"] = ["x": ["mode": "bypass"]] }),
            ("profile off with resolver", mutated { $0["profiles"] = ["x": ["mode": "encryptionOff", "primary": ["protocol": "udp", "host": "192.0.2.1"]]] }),
            ("profile resolver without primary", mutated { $0["profiles"] = ["x": ["mode": "resolver"]] }),
            ("profile resolver bad endpoint", mutated { $0["profiles"] = ["x": ["mode": "resolver", "primary": ["protocol": "carrier-pigeon", "host": "h"]]] }),
            ("profile id empty", mutated { $0["profiles"] = ["": ["mode": "encryptionOff"]] }),
            ("profiles not a dictionary", mutated { $0["profiles"] = ["x"] }),
            ("active profile wrong type", mutated { $0["activeProfile"] = 3 }),
            ("active profile empty", mutated { $0["activeProfile"] = "" }),
            ("bootstrap on DoT", mutated { $0["primary"] = ["protocol": "tls", "host": "192.0.2.1", "bootstrapAddress": "192.0.2.2"] }),
            (
                "bootstrap not numeric",
                mutated { $0["primary"] = ["protocol": "https", "host": "doh.example", "url": "https://doh.example/q", "bootstrapAddress": "x.example"] }
            ),
            (
                "bootstrap not a string",
                mutated { $0["primary"] = ["protocol": "https", "host": "doh.example", "url": "https://doh.example/q", "bootstrapAddress": 4] }
            )
        ]
        XCTAssertNoThrow(try DNSProxySettings(dictionary: good))
        for (label, dictionary) in bad {
            XCTAssertThrowsError(try DNSProxySettings(dictionary: dictionary), label) { XCTAssertTrue($0 is DNSProxySettingsError, label) }
        }
    }
}
