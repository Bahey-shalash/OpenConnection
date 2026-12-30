import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DNSProxyCore

/// `DNSActiveProfileWatcher`: it applies the profile its source reports to the router, keeps the last one when the source fails, and
/// polls in the background until stopped. The source over the real service is in `XPCDNSObservationSinkIntegrationTests`.
struct DNSActiveProfileWatcherTests {
    actor Script: DNSActiveProfileSource {
        var results: [Result<DNSServiceState, Error>]
        init(_ profiles: [Result<String?, Error>]) { results = profiles.map { $0.map { DNSServiceState(activeProfile: $0) } } }
        init(states: [DNSServiceState]) { results = states.map { .success($0) } }
        init(settingsRevisions: [UInt64?]) { results = settingsRevisions.map { .success(DNSServiceState(activeProfile: nil, settingsRevision: $0)) } }
        func currentState() async throws -> DNSServiceState { results.isEmpty ? DNSServiceState(activeProfile: nil) : try results.removeFirst().get() }
        func nextState(after stateID: String) async throws -> DNSServiceState { throw DNSRoutingError.noSystemResolver }
    }

    @Test("the watcher applies changes and keeps the last profile when the source fails")
    func watcherAppliesChangesAndKeepsTheLastProfileWhenTheSourceFails() async {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "home", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let watcher = DNSActiveProfileWatcher(
            source: Script([.success("home"), .success("work"), .failure(DNSRoutingError.noSystemResolver), .success(nil)]), router: router)
        let steps = [await watcher.refresh(), await watcher.refresh(), await watcher.refresh()]
        #expect(steps == [false, true, false])
        #expect(router.activeProfile == "work", "a failing source leaves the profile alone")
        let cleared = await watcher.refresh()
        #expect(cleared)
        #expect(router.activeProfile == nil)
    }

    @Test("the first settings revision and every other one ask for the settings again, until that worked; a service without one never does")
    func newSettingsRevisionsAskForTheSettingsAgain() async {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: nil, systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let asked = Mutex(0)
        // The service cannot answer the second time it is asked.
        let watcher = DNSActiveProfileWatcher(source: Script(settingsRevisions: [nil, 4, 4, 5, 5, 5, 2]), router: router) {
            asked.withLock {
                $0 += 1
                return $0 != 2
            }
        }
        var counts: [Int] = []
        for _ in 0..<7 {
            await watcher.refresh()
            counts.append(asked.withLock { $0 })
        }
        #expect(counts == [0, 1, 1, 2, 3, 3, 4])
    }

    @Test("another active profile asks for the settings again, because the proxy keeps a copy that names it")
    func anotherProfileAsksForTheSettingsAgain() async {
        let router = DNSRoutedUpstream(table: DNSRoutingTable(base: .system), activeProfile: "home", systemResolvers: nil) { _, _ in
            throw DNSRoutingError.noSystemResolver
        }
        let asked = Mutex(0)
        let profiles = ["home", "home", "work", "work", nil]
        let watcher = DNSActiveProfileWatcher(
            source: Script(states: profiles.map { DNSServiceState(activeProfile: $0, settingsRevision: 7) }), router: router
        ) {
            asked.withLock { $0 += 1 }
            return true
        }
        var counts: [Int] = []
        for _ in profiles {
            await watcher.refresh()
            counts.append(asked.withLock { $0 })
        }
        #expect(counts == [1, 1, 2, 2, 3])
    }

    @Test("a service that cannot tell is asked every interval until the watcher stops")
    func aServiceThatCannotTellIsAskedAgain() async throws {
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
        #expect(router.activeProfile == "work", "no poll after the stop")
    }
}
