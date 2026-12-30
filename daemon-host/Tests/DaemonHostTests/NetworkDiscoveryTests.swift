import Foundation
import PolicyWire
import Testing

@testable import DaemonHost

/// What reaches the configuration service of the network reports, and when. The topics are in the extensions.
struct NetworkDiscoveryTests {
    let bench = DiscoveryBench()

    @Test("a change that failed is tried again after a growing wait until it is applied, and then nothing waits")
    func aFailedChangeIsTriedAgainAfterAGrowingWait() async {
        await bench.discovery.start()
        bench.target.refuse(3)
        await bench.report(.wifi("10.0.0.1"))
        #expect(bench.target.changes.count == 1)
        for (attempt, wait) in [(2, 1.0), (3, 2), (4, 4)] {
            await bench.clock.waitForSleepers()
            bench.clock.advance(by: wait - 0.5)
            await bench.discovery.idle()
            #expect(bench.clock.sleeperCount == 1, "attempt \(attempt) came early")
            #expect(await bench.pass(0.5, until: attempt))
        }
        #expect(bench.target.changes.allSatisfy { $0.gateway == "10.0.0.1" })
        #expect(await bench.discovery.reported == 1)
        #expect(bench.clock.sleeperCount == 0, "nothing failed any more, so nothing waits")
        await bench.report(.wifi("10.0.0.1"))
        #expect(bench.target.changes.count == 4, "the network in force is not reported again")
        await bench.discovery.stop()
    }

    @Test("the wait stops growing at its limit")
    func theWaitStopsGrowingAtItsLimit() async {
        await bench.discovery.start()
        bench.target.refuse(.max)
        await bench.report(.wifi("10.0.0.1"))
        for attempt in 2...14 { #expect(await bench.pass(HostPolicy.networkRetryLimit, until: attempt)) }
        await bench.discovery.stop()
    }

    @Test("a repeated report tries a failed change again at once")
    func aRepeatedReportTriesAFailedChangeAgain() async {
        await bench.discovery.start()
        bench.target.refuse(1)
        await bench.report(.wifi("10.0.0.1"))
        #expect(await bench.discovery.reported == 0)
        await bench.report(.wifi("10.0.0.1"))
        #expect(bench.target.changes.count == 2)
        #expect(await bench.discovery.reported == 1)
        #expect(bench.clock.sleeperCount == 0)
        await bench.discovery.stop()
    }

    @Test("a newer network takes the place of a failed one, which is not tried again")
    func aNewerNetworkTakesThePlaceOfAFailedOne() async {
        await bench.discovery.start()
        await bench.report(.wifi("10.0.0.1"))
        bench.target.refuse(1)
        await bench.report(.wifi("10.0.0.2"))
        await bench.clock.waitForSleepers()
        await bench.report(.wifi("10.0.0.3"))
        #expect(bench.clock.sleeperCount == 0)
        bench.clock.advance(by: 3_600)
        await bench.discovery.idle()
        #expect(bench.target.changes.map(\.gateway) == ["10.0.0.1", "10.0.0.2", "10.0.0.3"])
        await bench.discovery.stop()
    }

    @Test("back in the network before the failed one, that network is applied again")
    func backInTheNetworkBeforeTheFailedOne() async {
        await bench.discovery.start()
        await bench.report(.wifi("10.0.0.1"))
        bench.target.refuse(1)
        await bench.report(.wifi("10.0.0.2"))
        await bench.report(.wifi("10.0.0.1"))
        #expect(bench.target.changes.map(\.gateway) == ["10.0.0.1", "10.0.0.2", "10.0.0.1"], "the failed change may have been applied in part")
        await bench.discovery.stop()
    }

    @Test("stopping drops the retry, and a report after it is not handled")
    func stoppingDropsTheRetry() async {
        await bench.discovery.start()
        bench.target.refuse(1)
        await bench.report(.wifi("10.0.0.1"))
        await bench.clock.waitForSleepers()
        await bench.discovery.stop()
        #expect(bench.clock.sleeperCount == 0)
        bench.clock.advance(by: 3_600)
        await bench.report(.wifi("10.0.0.2"))
        #expect(bench.target.changes.count == 1)
    }
}
