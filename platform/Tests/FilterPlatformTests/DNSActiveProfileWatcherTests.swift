import Foundation
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSActiveProfileWatcher`: it applies the profile its source reports to the router, keeps the last one when the source fails, and
/// polls in the background until stopped. The source over the real service is in `XPCDNSObservationSinkIntegrationTests`.
struct DNSActiveProfileWatcherTests {
    actor Script: DNSActiveProfileSource {
        var results: [Result<String?, Error>]
        init(_ results: [Result<String?, Error>]) { self.results = results }
        func currentActiveProfile() async throws -> String? { results.isEmpty ? nil : try results.removeFirst().get() }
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

    @Test("background polling starts and stops")
    func backgroundPollingStartsAndStops() async throws {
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
