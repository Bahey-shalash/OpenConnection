import Foundation
import PolicyCore
import Testing

@testable import DaemonHost

/// What the dynamic store's values say, in the shapes macOS writes them.
struct NetworkServicesTests {
    private var wifi: [String: Any] {
        [
            "Setup:/Network/Service/W": ["UserDefinedName": "Wi-Fi"],
            "Setup:/Network/Service/W/Interface": ["DeviceName": "en0", "Hardware": "AirPort", "Type": "Ethernet", "UserDefinedName": "Wi-Fi"],
            "State:/Network/Service/W/IPv4": ["Addresses": ["192.168.1.20"], "InterfaceName": "en0", "Router": "192.168.1.1"]
        ]
    }
    private func read(_ more: [String: Any] = [:]) -> NetworkServices { NetworkServices(store: wifi.merging(more) { $1 }) }
    private func tunnel(_ id: String, name: String? = nil, server: String? = nil, interface: String = "utun7") -> [String: Any] {
        var state: [String: Any] = ["Addresses": ["10.9.0.2"], "InterfaceName": interface]
        state["ServerAddress"] = server
        var values: [String: Any] = ["State:/Network/Service/\(id)/IPv4": state]
        if let name { values["Setup:/Network/Service/\(id)"] = ["UserDefinedName": name] }
        return values
    }

    @Test("a VPN has its name from System Settings and its server from the connection")
    func aVPNHasItsNameAndItsServer() {
        #expect(read(tunnel("V", name: "Office", server: "vpn.example")).vpns == [VPNConnection(name: "Office", server: "vpn.example")])
        #expect(read(tunnel("V", name: "Office", interface: "ipsec0")).vpns == [VPNConnection(name: "Office")])
        #expect(read(tunnel("V", server: "198.51.100.7")).vpns == [VPNConnection(server: "198.51.100.7")])
        #expect(read(tunnel("V")).vpns == [VPNConnection()], "an app that gives its connection no name")
        #expect(read(tunnel("V", name: " ", server: "")).vpns == [VPNConnection()])
        let two = tunnel("V", name: "Office").merging(tunnel("U", name: "Home", interface: "utun8")) { $1 }
        #expect(read(two).vpns.map(\.name) == ["Home", "Office"], "in one order, whatever the store's")
    }

    @Test("a VPN that is set up but not connected, and the network itself, are none")
    func onlyAConnectedVPNCounts() {
        #expect(read().vpns.isEmpty)
        #expect(read(["Setup:/Network/Service/V": ["UserDefinedName": "Office"]]).vpns.isEmpty)
        #expect(NetworkServices(store: [:]) == NetworkServices())
    }

    @Test("the tunnels macOS keeps for itself are no VPN")
    func theTunnelsOfMacOSAreNoVPN() {
        for address in ["fe80::1234%utun3", "fd12:3456:789a::1", "", "nonsense"] {
            let own: [String: Any] = ["State:/Network/Service/A/IPv6": ["Addresses": [address], "InterfaceName": "utun3", "Router": "fe80::"]]
            #expect(read(own).vpns.isEmpty, "\(address)")
        }
        let ownFour: [String: Any] = ["State:/Network/Service/A/IPv4": ["Addresses": ["169.254.3.4"], "InterfaceName": "utun3"]]
        #expect(read(ownFour).vpns.isEmpty)
        let six: [String: Any] = ["State:/Network/Service/A/IPv6": ["Addresses": ["2001:db8::2"], "InterfaceName": "utun3"]]
        #expect(read(six).vpns == [VPNConnection()], "one that leads to other networks is a VPN")
    }

    @Test("a dial-up line is a VPN only with L2TP")
    func aDialUpLineIsAVPNOnlyWithL2TP() {
        func line(_ kind: String) -> [String: Any] {
            tunnel("P", name: "Line", interface: "ppp0").merging(["Setup:/Network/Service/P/Interface": ["Type": "PPP", "SubType": kind]]) { $1 }
        }
        #expect(read(line("L2TP")).vpns.map(\.name) == ["Line"])
        #expect(read(line("PPPoE")).vpns.isEmpty)
        #expect(read(tunnel("P", name: "Line", interface: "ppp0")).vpns.isEmpty)
    }

    @Test("the network under a VPN is the one service with a router")
    func theNetworkUnderAVPNIsTheOneServiceWithARouter() {
        let home = ObservedPath(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "192.168.1.1")
        #expect(read(tunnel("V", name: "Office")).uplink == home)
        let cable: [String: Any] = ["State:/Network/Service/C/IPv4": ["Addresses": ["10.0.0.5"], "InterfaceName": "en7", "Router": "10.0.0.1"]]
        #expect(read(cable).uplink == nil, "nothing says which of two carries the VPN")
        #expect(NetworkServices(store: cable).uplink == ObservedPath(satisfied: true, interfaceName: "en7", interfaceKind: .wired, gateway: "10.0.0.1"))
    }

    @Test("values of another kind than expected are passed over")
    func valuesOfAnotherKindArePassedOver() {
        let odd: [String: Any] = [
            "State:/Network/Service/A/IPv4": "text", "State:/Network/Service/B/IPv4": ["InterfaceName": 7, "Addresses": "10.0.0.1"],
            "State:/Network/Service//IPv4": [String: Any](), "State:/Network/Service/C/IPv4": ["InterfaceName": "utun9", "Addresses": [7]],
            "State:/Network/Interface/utun9/IPv4": ["InterfaceName": "utun9", "Addresses": ["10.9.0.2"]], "Setup:/Network/Service/A": 3
        ]
        #expect(read(odd) == read())
    }
}
