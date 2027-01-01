import Foundation
import PolicyWire
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// "Run Test" in the DNS settings: a lookup through macOS, and what the DNS proxy's log says about it.
@MainActor struct DNSTestRunnerTests {
    /// Runs `during` when the name is looked up, which is when the proxy would log it.
    private final class ScriptedLookup: NameLookup, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        private let hasAddress: Bool
        private let during: @Sendable (String) -> Void
        var names: [String] { lock.withLock { asked } }
        init(hasAddress: Bool = true, during: @escaping @Sendable (String) -> Void = { _ in }) {
            self.hasAddress = hasAddress
            self.during = during
        }
        func finds(_ name: String) async -> Bool {
            lock.withLock { asked.append(name) }
            during(name)
            return hasAddress
        }
    }
    private func makeRunner(_ dns: FakeDNS?, _ lookup: ScriptedLookup, custom: String? = nil, clock: ManualClock = ManualClock()) -> DNSTestRunner {
        let store = RuleStore(clock: clock)
        store.settings.dns.testDomainIsCustom = custom != nil
        store.settings.dns.testDomain = custom ?? ""
        let runner = DNSTestRunner(store: store, lookup: lookup, clock: clock)
        runner.source = { dns }
        return runner
    }
    private func entry(_ outcome: DNSLogOutcome = .answered, _ change: (inout DNSLogEntry) -> Void = { _ in }) throws -> DNSLogEntry {
        var entry = try FakeDNS.entry(2, outcome: outcome.rawValue)
        change(&entry)
        return entry
    }

    @Test("a made-up name is looked up, and the server that answered is named")
    func aMadeUpNameIsLookedUp() async throws {
        let dns = try FakeDNS()
        dns.set([try FakeDNS.entry(1)])
        let lookup = ScriptedLookup(hasAddress: false) { name in
            guard let entry = try? FakeDNS.entry(2, name: name) else { return }
            dns.set([entry])
        }
        let runner = makeRunner(dns, lookup)
        await runner.run()
        let name = try #require(lookup.names.first)
        #expect(name.hasPrefix("random-") && name.hasSuffix(".example.com"))
        #expect(runner.result == DNSTestResult(domain: name, message: "dns.example.org answered. The lookup was encrypted (DNS over HTTPS (DoH))."))
        #expect(dns.filters.last?.afterSequence == 1 && dns.filters.last?.nameContains == name)
        #expect(!runner.isRunning)
    }

    @Test("a name typed as an address of a page or in another script is asked for as the name programs use")
    func aTypedNameIsAskedForAsProgramsDo() async throws {
        for (typed, name) in [("https://www.Example.com/page", "www.example.com"), ("bücher.example", "xn--bcher-kva.example")] {
            let dns = try FakeDNS()
            let lookup = ScriptedLookup { asked in dns.set([try? FakeDNS.entry(1, name: asked)].compactMap { $0 }) }
            let runner = makeRunner(dns, lookup, custom: typed)
            await runner.run()
            #expect(lookup.names == [name])
            #expect(runner.result?.domain == typed)
            #expect(runner.result?.message.hasPrefix("dns.example.org answered.") == true)
        }
    }

    @Test("what is no name of a site is not looked up", arguments: ["", "  ", "word", "192.0.2.1"])
    func whatIsNoNameIsNotLookedUp(typed: String) async throws {
        let lookup = ScriptedLookup()
        let runner = makeRunner(try FakeDNS(), lookup, custom: typed)
        await runner.run()
        #expect(lookup.names.isEmpty)
        #expect(runner.result?.message == "Enter the name of a site, for example example.com.")
    }

    @Test("without a reporting proxy nothing is looked up and the result says why")
    func withoutAReportingProxyNothingIsLookedUp() async throws {
        let dns = try FakeDNS()
        dns.snapshot = try FakeDNS.snapshot(queries: 1, stale: true)
        let lookup = ScriptedLookup()
        let runner = makeRunner(dns, lookup)
        await runner.run()
        #expect(lookup.names.isEmpty)
        #expect(runner.result?.message == "The DNS proxy is not running, so your DNS servers could not be tested.")
    }

    @Test("the lookup waits until the proxy has started its log")
    func theLookupWaitsForTheLog() async throws {
        let clock = ManualClock()
        let dns = try FakeDNS()
        dns.snapshot.loggingActive = false
        let lookup = ScriptedLookup { name in dns.set([try? FakeDNS.entry(1, name: name)].compactMap { $0 }) }
        let runner = makeRunner(dns, lookup, clock: clock)
        let running = Task { await runner.run() }
        await clock.waitForSleepers()
        #expect(runner.isRunning && lookup.names.isEmpty)
        await runner.run()
        #expect(runner.result == nil, "a second click while one runs does nothing")
        clock.advance(by: 3)
        await running.value
        #expect(lookup.names.count == 1)
        #expect(runner.result?.message.hasPrefix("dns.example.org answered.") == true)
    }

    @Test("a lookup the proxy never logged is reported after a while")
    func aLookupTheProxyNeverLogged() async throws {
        let clock = ManualClock()
        let runner = makeRunner(try FakeDNS(), ScriptedLookup(), clock: clock)
        let running = Task { await runner.run() }
        await clock.waitForSleepers()
        clock.advance(by: 10)
        await running.value
        #expect(runner.result?.message.hasPrefix("The DNS proxy did not see this lookup.") == true)
    }

    @Test("a log that cannot be read is reported")
    func aLogThatCannotBeRead() async throws {
        let dns = try FakeDNS()
        dns.failure = StoreError.invalid("no")
        let runner = makeRunner(dns, ScriptedLookup())
        await runner.run()
        #expect(runner.result?.message.hasPrefix("DNS activity could not be read") == true)
    }

    @Test("each way a lookup can end has its own sentence")
    func eachWayALookupCanEnd() throws {
        let plain = try entry { $0.dnsProtocol = .udp }
        #expect(DNSTestRunner.describe(plain, isMissing: false) == "dns.example.org answered. The lookup was not encrypted.")
        let system = try entry {
            $0.dnsProtocol = nil
            $0.resolver = nil
        }
        #expect(DNSTestRunner.describe(system, isMissing: true) == "System DNS answered. The lookup was not encrypted. It knows no address for this name.")
        let backup = try entry { $0.usedSecondary = true }
        #expect(DNSTestRunner.describe(backup, isMissing: false).hasSuffix("The first server failed or was too slow, so the backup server was used."))
        #expect(DNSTestRunner.describe(try entry(.blocked), isMissing: true).hasPrefix("One of your rules or lists blocks this name"))
        #expect(DNSTestRunner.describe(try entry(.timeout), isMissing: true) == "dns.example.org did not answer in time.")
        let failed = try entry(.serverFailure) { $0.message = "TLS failed" }
        #expect(DNSTestRunner.describe(failed, isMissing: true) == "The lookup through dns.example.org failed. (TLS failed)")
    }

    @Test("the real lookup finds a name every Mac knows and gives up on one that cannot exist")
    func theRealLookup() async {
        #expect(await SystemNameLookup().finds("localhost"))
        #expect(await !SystemNameLookup().finds(String(repeating: "a", count: 300)))
    }
}

/// The Details of a lookup in the DNS log.
@MainActor struct DNSLogEntryTests {
    private func entry(_ outcome: String, _ message: String?, answer: String? = nil, code: Int? = nil) throws -> DNSLogEntry {
        var entry = try FakeDNS.entry(1, outcome: outcome)
        (entry.message, entry.answerSummary, entry.responseCode) = (message, answer, code)
        return entry
    }

    @Test("an answered lookup shows the answer, not the code it came with")
    func answers() throws {
        #expect(try entry("answered", "NOERROR, 1 answer", answer: "A 192.0.2.1", code: 0).details == "A 192.0.2.1")
        #expect(try entry("answered", "NXDOMAIN", code: 3).details == "This name does not exist")
        #expect(try entry("answered", "NOERROR", code: 0).details == "No entry of this kind")
        #expect(try entry("answered", "REFUSED", code: 5).details == "REFUSED")
    }

    @Test("a failed lookup says in the person's language why it failed", .shippedCatalogue("de"))
    func reasonsInGerman() throws {
        let failed = try entry("serverFailure", "resolver unreachable")
        #expect(failed.details == "Der Server war nicht erreichbar")
        #expect(DNSTestRunner.describe(failed, isMissing: true).contains("Der Server war nicht erreichbar"))
        #expect(DNSLogEntry.words(for: "resolver timed out") == "Der Server hat nicht rechtzeitig geantwortet", "the card of a server says it too")
        let silent = try entry("dropped", nil)
        #expect(DNSTestRunner.describe(silent, isMissing: true).contains(silent.outcome.title))
        #expect(try entry("serverFailure", "HTTP status 503").details == "HTTP status 503")
    }
}

/// The card of a DNS server.
@MainActor struct DNSResolverCardTests {
    /// The proxy remembers a server's last error for as long as it runs, and the card counts two minutes.
    @Test("a card shows an error only while one of the lookups it counts failed")
    func anErrorOfLongAgoIsNotShown() throws {
        var snapshot = try FakeDNS.snapshot(queries: 10)
        snapshot.report?.primaryResolverMetrics?.lastError = "resolver unreachable"
        snapshot.report?.secondaryResolverMetrics?.lastError = "resolver unreachable"
        let model = DNSDashboardModel()
        model.apply(snapshot)
        #expect(model.cards.map(\.failed) == [0, 1])
        #expect(model.cards.map(\.lastError) == [nil, "The server could not be reached"])
    }
}
