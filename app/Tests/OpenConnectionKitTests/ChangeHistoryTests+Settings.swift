import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// What a minus button in Settings removes comes back with Undo, and no older change is taken back in its place.
extension ChangeHistoryTests {
    private func settingsGraph() throws -> AppGraph {
        let graph = AppGraph.testing(clock: ManualClock())
        try graph.store.repository.add(Rule(id: "old", action: .deny, destination: Destination(.host, "old.example")))
        try graph.history.perform("Delete Rule") { try graph.store.repository.delete(ruleIDs: ["old"]) }
        graph.store.settings.monitor.additionalLocalRanges = ["10.0.0.0/8", "192.168.5.0/24", "172.16.0.0/12"]
        return graph
    }
    private func removeRange(_ range: String, in graph: AppGraph) {
        graph.history.remove(range, from: \.monitor.additionalLocalRanges, in: graph.store.settingsStore, name: "Remove Address Range", saying: "Removed")
    }

    @Test("an entry removed in Settings comes back to its place, and the older change stays")
    func removedSettingComesBack() throws {
        let graph = try settingsGraph()
        removeRange("192.168.5.0/24", in: graph)
        #expect(graph.history.undoName == "Remove Address Range")
        #expect(graph.history.said?.offersUndo == true)
        graph.history.undo()
        #expect(graph.store.settings.monitor.additionalLocalRanges == ["10.0.0.0/8", "192.168.5.0/24", "172.16.0.0/12"])
        #expect(graph.store.repository.rules.isEmpty, "the rule deleted before stays deleted")
        graph.history.redo()
        #expect(graph.store.settings.monitor.additionalLocalRanges == ["10.0.0.0/8", "172.16.0.0/12"])
    }

    @Test("two entries come back one after another, also when another was added since")
    func twoEntriesComeBack() throws {
        let graph = try settingsGraph()
        removeRange("10.0.0.0/8", in: graph)
        removeRange("172.16.0.0/12", in: graph)
        graph.store.settings.monitor.additionalLocalRanges.append("100.64.0.0/10")
        graph.history.undo()
        graph.history.undo()
        #expect(graph.store.settings.monitor.additionalLocalRanges == ["10.0.0.0/8", "192.168.5.0/24", "172.16.0.0/12", "100.64.0.0/10"])
    }

    @Test("a cleared shortcut and a forgotten network come back, unless the value was changed again")
    func clearedValueComesBack() throws {
        let graph = try settingsGraph()
        let store = graph.store.settingsStore
        let combo = HotKeyCombo(keyCode: 45, modifiers: 6400)
        store.settings.hotKeys.monitor = combo
        graph.history.remove(in: store, at: \.hotKeys.monitor, name: "Clear Shortcut", saying: "Cleared") { $0 = nil }
        graph.history.undo()
        #expect(store.settings.hotKeys.monitor == combo)

        let network = NetworkMatch(wifiSSID: "Cafe")
        store.settings.profiles.rememberedNetworks.remember(.nothing, on: network)
        graph.history.remove(in: store, at: \.profiles.rememberedNetworks, name: "Remove Network", saying: "Removed") { $0.forget(network) }
        #expect(store.settings.profiles.rememberedNetworks.entries.isEmpty)
        store.settings.profiles.rememberedNetworks.remember(.deactivate, on: NetworkMatch(wifiSSID: "Office"))
        graph.history.undo()
        #expect(store.settings.profiles.rememberedNetworks.entries.map(\.network.wifiSSID) == ["Office"], "what is newer stays")
    }

    @Test("while settings editing is off, Undo says so and keeps the step")
    func lockedSettingsAreNotTakenBack() throws {
        let graph = try settingsGraph()
        removeRange("10.0.0.0/8", in: graph)
        graph.store.settings.security.allowSettingsEditing = false
        graph.history.undo()
        #expect(graph.store.settings.monitor.additionalLocalRanges.count == 2)
        #expect(graph.history.undoName == "Remove Address Range")
        #expect(graph.history.said?.offersUndo == false)
    }
}
