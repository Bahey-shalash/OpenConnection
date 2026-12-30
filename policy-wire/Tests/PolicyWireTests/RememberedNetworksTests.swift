import Foundation
import PolicyCore
import Testing

@testable import PolicyWire

/// The answers about single networks: what is kept, what is found again and what a settings file may hold.
struct RememberedNetworksTests {
    private let router = "10:00:00:00:00:01"
    private let cafe = NetworkMatch(networkFingerprint: "gw:10.0.0.1", wifiSSID: "Cafe")

    private func read(_ list: String) -> RememberedNetworks {
        ServiceSettings(json: Data(#"{"settings":{"profiles":{"rememberedNetworks":\#(list)}}}"#.utf8)).rememberedNetworks
    }

    @Test("an answer is found again on its network only, and a newer one replaces it")
    func anAnswerIsFoundAgainOnItsNetworkOnly() {
        var networks = RememberedNetworks()
        networks.remember(.nothing, on: cafe)
        networks.remember(.deactivate, on: NetworkMatch(networkFingerprint: "gw:172.16.0.1", routerHardwareAddress: router))
        #expect(networks.action(for: NetworkContext(interfaceName: "en0", networkFingerprint: "gw:10.0.0.1", wifiSSID: "Cafe")) == .nothing)
        #expect(networks.action(for: NetworkContext(networkFingerprint: "gw:10.0.0.2", wifiSSID: "Cafe")) == nil, "another router")
        #expect(networks.action(for: NetworkContext(networkFingerprint: "gw:172.16.0.1", routerHardwareAddress: router, wifiSSID: "Office")) == .deactivate)
        #expect(networks.action(for: NetworkContext()) == nil)
        networks.remember(.deactivate, on: cafe)
        #expect(networks.entries.count == 2)
        #expect(networks.action(for: NetworkContext(networkFingerprint: "gw:10.0.0.1", wifiSSID: "Cafe")) == .deactivate)
        networks.forget(cafe)
        #expect(networks.entries.map(\.network) == [NetworkMatch(networkFingerprint: "gw:172.16.0.1", routerHardwareAddress: router)])
    }

    @Test("a network without anything to know it by is not remembered, and neither is an action that needs more")
    func onlyUsableAnswersAreRemembered() {
        var networks = RememberedNetworks()
        networks.remember(.nothing, on: NetworkMatch())
        networks.remember(.ask, on: cafe)
        networks.remember(.activate, on: cafe)
        #expect(networks == RememberedNetworks())
    }

    @Test("the oldest answers go when there are too many, also in a file")
    func theOldestAnswersGo() throws {
        var networks = RememberedNetworks()
        for i in 0...RememberedNetworks.limit { networks.remember(.nothing, on: NetworkMatch(wifiSSID: "Net \(i)")) }
        #expect(networks.entries.count == RememberedNetworks.limit)
        #expect(networks.entries.first?.network.wifiSSID == "Net 1")
        #expect(networks.entries.last?.network.wifiSSID == "Net \(RememberedNetworks.limit)")
        let tooMany = (0...RememberedNetworks.limit).map { #"{"network":{"wifiSSID":"Net \#($0)"},"action":"nothing"}"# }.joined(separator: ",")
        #expect(read("[\(tooMany)]") == networks)
    }

    @Test("what a file holds that this build cannot use costs only itself")
    func unusableEntriesCostOnlyThemselves() throws {
        let known = #"{"network":{"networkFingerprint":"gw:10.0.0.1","wifiSSID":"Cafe"},"action":"deactivate","added by":"a later version"}"#
        let list = #"[{"network":{"wifiSSID":"A"},"action":"from the future"},7,{"action":"nothing"},{"network":{},"action":"nothing"},\#(known)]"#
        #expect(read(list).entries == [RememberedNetworks.Entry(network: cafe, action: .deactivate)])
        for wrong in ["7", #""text""#, "{}", "null", "[]"] { #expect(read(wrong) == RememberedNetworks(), "\(wrong)") }
        #expect(ServiceSettings(json: Data("{}".utf8)).rememberedNetworks == RememberedNetworks())
        let networks = read(list)
        #expect(try JSONDecoder().decode(RememberedNetworks.self, from: JSONEncoder().encode(networks)) == networks)
    }
}
