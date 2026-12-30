import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import DaemonHost

/// VPNs on top of a network: they come, go and change their name while the network stays.
extension NetworkDiscoveryTests {
    private func emit(_ vpns: [VPNConnection] = [], uplink: ObservedPath? = nil) async {
        bench.services.emit(vpns: vpns, uplink: uplink)
        await bench.discovery.idle()
    }

    @Test("a VPN that connects, is renamed and goes is a change each time, and nothing else is")
    func aVPNThatComesIsRenamedAndGoesIsAChange() async {
        await bench.discovery.start()
        await bench.report(.bare("en5"))
        #expect(bench.target.changes.last?.vpns == nil)
        let office = VPNConnection(name: "Office", server: "vpn.example")
        await emit([office])
        await emit([office])
        #expect(bench.target.changes.count == 2)
        #expect(bench.target.changes.last?.vpns == [office])
        #expect(bench.target.changes.last?.vpnRemoteHostname == "vpn.example", "what a version before the names reads")
        #expect(bench.target.changes.last?.interfaceName == "en5")
        await emit([VPNConnection(name: "Work", server: "vpn.example")])
        #expect(bench.target.changes.last?.vpns?.first?.name == "Work")
        await emit()
        #expect(bench.target.changes.count == 4)
        #expect(bench.target.changes.last?.vpns == nil && bench.target.changes.last?.vpnRemoteHostname == nil)
        await bench.discovery.stop()
        #expect(!bench.services.isFollowed)
    }

    @Test("a VPN that is connected already is in the first report")
    func aConnectedVPNIsInTheFirstReport() async {
        bench.services.emit(vpns: [VPNConnection(name: "Office")])
        await bench.discovery.start()
        await bench.report(.bare("en5"))
        #expect(bench.target.changes.map { $0.vpns?.first?.name } == ["Office"])
        await bench.discovery.stop()
    }

    @Test("under a VPN that takes the default route the network stays the one this Mac joined, with its router")
    func theNetworkUnderAVPNStaysTheSame() async {
        let home = ObservedPath.wifi("192.168.1.1")
        let tunnel = ObservedPath(satisfied: true, interfaceName: "utun7", interfaceKind: .other)
        bench.routers["192.168.1.1"] = "10:00:00:00:00:01"
        await bench.discovery.start()
        await emit(uplink: home)
        await bench.report(home)
        await emit([VPNConnection(name: "Office")], uplink: home)
        await bench.report(tunnel)
        #expect(bench.target.changes.count == 2, "only the VPN was new")
        #expect(bench.target.changes.last?.gateway == "192.168.1.1")
        #expect(bench.target.changes.last?.routerHardwareAddress == "10:00:00:00:00:01")
        // Another network under the same VPN.
        await emit([VPNConnection(name: "Office")], uplink: .wifi("10.0.0.1"))
        #expect(bench.target.changes.last?.gateway == "10.0.0.1")
        #expect(bench.target.changes.last?.routerHardwareAddress == nil)
        // Nothing says which network it is: it is not taken for a known one.
        await emit([VPNConnection(name: "Office")])
        #expect(bench.target.changes.last?.interfaceName == "utun7")
        #expect(bench.target.changes.last?.gateway == nil)
        await bench.report(.offline)
        #expect(bench.target.changes.last?.satisfied == false)
        await bench.discovery.stop()
    }

    @Test("a change of the services looks for the router again, which macOS may just have found")
    func aChangeOfTheServicesLooksForTheRouter() async {
        await bench.discovery.start()
        await bench.report(.wifi("192.168.1.1"))
        await bench.finishLooking()
        bench.routers["192.168.1.1"] = "10:00:00:00:00:01"
        await emit()
        #expect(bench.target.changes.last?.routerHardwareAddress == "10:00:00:00:00:01")
        await bench.discovery.stop()
    }
}
