import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The fail mode across a restart of the extension, on the in-memory file system. Two states on one file stand for two runs.
struct SavedFailModeTests {
    private let file = URL(fileURLWithPath: "/data/filter-fail-mode")
    private let fileSystem = InMemoryFileSystem()
    private var saved: SavedFailMode { SavedFailMode(url: file, fileSystem: fileSystem) }

    @Test("a restarted filter keeps to the learned mode before the service answers", arguments: [FilterFailMode.denyOnOverload, .denyAll])
    func aRestartedFilterKeepsTheMode(mode: FilterFailMode) throws {
        FailModeState(saved: saved).learn(mode)
        let next = FailModeState(saved: saved)
        #expect(next.current == FailMode(mode))
        #expect(next.verdict(for: .noBridge) == (mode == .denyAll ? .deny : .allow))
        #expect(try fileSystem.attributes(file).mode == 0o600)
    }

    @Test("going back to allowing is kept too")
    func goingBackToAllowIsKept() {
        FailModeState(saved: saved).learn(.denyAll)
        FailModeState(saved: saved).learn(.allow)
        #expect(FailModeState(saved: saved).current == .allowAlways)
    }

    @Test("no file, a damaged file, a long one and a mode of a newer version all start by allowing", arguments: ["", "denyall", "laterMode", "long"])
    func whatCannotBeReadAllows(content: String) {
        #expect(FailModeState(saved: saved).current == .allowAlways)
        fileSystem.seed(file, Data((content == "long" ? "denyAll" + String(repeating: " ", count: 100) : content).utf8))
        #expect(FailModeState(saved: saved).current == .allowAlways)
    }

    @Test("a mode this version does not know replaces the saved one")
    func anUnknownModeReplacesTheSavedOne() {
        FailModeState(saved: saved).learn(.denyAll)
        FailModeState(saved: saved).learn(.unknown("later"))
        #expect(FailModeState(saved: saved).current == .allowAlways)
    }

    @Test("a provider that starts with a saved deny mode drops a flow while no service is there")
    func aProviderStartsWithTheSavedMode() async throws {
        guard #available(macOS 15.4, *) else { return }
        FailModeState(saved: saved).learn(.denyAll)
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "drop")
        await provider.stopAndWait()
    }
}
