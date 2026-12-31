import Foundation
import PolicyWire
import Testing

@testable import DaemonHost

private let homeRouter = "10:00:00:00:00:01"
private let cafeRouter = "10:00:00:00:00:02"

/// Which router a network has: macOS may know it late, and two networks can use one address.
extension NetworkDiscoveryTests {
    @Test("two networks whose routers have one address are two networks")
    func twoRoutersWithOneAddressAreTwoNetworks() async {
        await bench.discovery.start()
        bench.routers["192.168.1.1"] = homeRouter
        await bench.report(.wifi("192.168.1.1"))
        await bench.report(.offline)
        bench.routers["192.168.1.1"] = cafeRouter
        await bench.report(.wifi("192.168.1.1"))
        #expect(bench.target.changes.map(\.routerHardwareAddress) == [homeRouter, nil, cafeRouter])
        #expect(bench.target.changes.allSatisfy { $0.isSettling == nil })
        await bench.discovery.stop()
    }

    @Test("a network is reported at once without its router, and again when the router is known")
    func aRouterKnownLateIsReportedLate() async throws {
        await bench.discovery.start()
        await bench.report(.wifi("192.168.1.1"))
        let first = try #require(bench.target.changes.first)
        #expect(first.routerHardwareAddress == nil)
        #expect(first.isSettling == true)
        bench.routers["192.168.1.1"] = homeRouter
        #expect(await bench.pass(HostPolicy.routerLooks[0], until: 2))
        #expect(bench.target.changes.last?.routerHardwareAddress == homeRouter)
        #expect(bench.target.changes.last?.isSettling == nil)
        await bench.discovery.stop()
    }

    @Test("the last network's router, still in the table right after joining, is corrected")
    func aLeftoverRouterIsCorrected() async {
        await bench.discovery.start()
        bench.routers["192.168.1.1"] = homeRouter
        await bench.report(.wifi("192.168.1.1"))
        await bench.report(.offline)
        await bench.report(.wifi("192.168.1.1"))
        bench.routers["192.168.1.1"] = cafeRouter
        #expect(await bench.pass(HostPolicy.routerLooks[0], until: 4))
        #expect(bench.target.changes.last?.routerHardwareAddress == cafeRouter)
        await bench.discovery.stop()
    }

    @Test("a router that stays unknown ends the looking, and the next report looks again")
    func aRouterThatStaysUnknownEndsTheLooking() async {
        await bench.discovery.start()
        await bench.report(.wifi("192.168.1.1"))
        await bench.finishLooking()
        #expect(bench.clock.sleeperCount == 0, "it settled, so nothing looks any more")
        #expect(bench.target.changes.map(\.isSettling) == [true, nil])
        bench.routers["192.168.1.1"] = homeRouter
        await bench.report(.wifi("192.168.1.1"))
        #expect(bench.target.changes.last?.routerHardwareAddress == homeRouter)
        await bench.discovery.stop()
    }

    @Test("a repeated report about a network whose router stayed unknown does not call it unsettled again")
    func aRepeatDoesNotUnsettleANetwork() async {
        await bench.discovery.start()
        await bench.report(.wifi("192.168.1.1"))
        await bench.finishLooking()
        await bench.report(.wifi("192.168.1.1"))
        await bench.finishLooking()
        #expect(bench.target.changes.map(\.isSettling) == [true, nil])
        await bench.report(.offline)
        await bench.report(.wifi("192.168.1.1"))
        #expect(bench.target.changes.last?.isSettling == true, "a network joined again settles again")
        await bench.discovery.stop()
    }

    @Test("an entry the kernel dropped does not take the router from a network this Mac did not leave")
    func aDroppedEntryKeepsTheRouter() async {
        await bench.discovery.start()
        bench.routers["192.168.1.1"] = homeRouter
        await bench.report(.wifi("192.168.1.1"))
        bench.routers["192.168.1.1"] = nil
        await bench.report(.wifi("192.168.1.1"))
        await bench.finishLooking()
        #expect(bench.target.changes.count == 1)
        await bench.discovery.stop()
    }

    @Test("nothing looks for a router without a network or without a router, and leaving or stopping ends it")
    func nothingLooksWithoutARouter() async {
        await bench.discovery.start()
        await bench.report(.offline)
        await bench.report(.bare("en5"))
        #expect(bench.clock.sleeperCount == 0)
        #expect(bench.routers.looks == 0)
        await bench.report(.wifi("192.168.1.1"))
        await bench.clock.waitForSleepers()
        await bench.report(.offline)
        #expect(bench.clock.sleeperCount == 0)
        await bench.report(.wifi("192.168.1.1"))
        await bench.clock.waitForSleepers()
        await bench.discovery.stop()
        #expect(bench.clock.sleeperCount == 0)
    }
}
