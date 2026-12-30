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

    /// Nothing saved is the first start: open, as before, so the Mac is not cut off before the service answers once.
    @Test("no file starts open and allows")
    func noFileStartsOpen() {
        #expect(FailModeState(saved: saved).current == .allowAlways)
        #expect(FailModeState(saved: saved).verdict(for: .noBridge) == .allow)
    }

    /// A damaged copy says nothing about what the person wanted, so it is no reason to take the Mac off the network (owner decision 1).
    @Test("a damaged saved state starts open, as on a first start", arguments: ["", "denyall", "{", #"{"protection":"sometimes","failMode":"allow"}"#, "long"])
    func aDamagedSavedStateStartsOpen(content: String) {
        fileSystem.seed(file, Data((content == "long" ? String(repeating: "x", count: 300) : content).utf8))
        let state = FailModeState(saved: saved)
        #expect(state.current == .allowAlways)
        #expect(state.verdict(for: .noBridge) == .allow)
        state.learn(.allow, protection: .closed)
        #expect(FailModeState(saved: saved).current.protection == .closed, "the next answer replaces the damaged copy")
    }

    @Test("a copy kept before this version is read as open, with its fail mode")
    func aLegacyCopyIsReadAsOpen() {
        fileSystem.seed(file, Data("denyAll".utf8))
        #expect(FailModeState(saved: saved).current == FailMode(.denyAll, protection: .open))
    }

    /// F-02: a saved Block Everything or Silent Deny state keeps denying across a restart, before the service answers.
    @Test("a saved closed state survives a restart and denies while the service is away")
    func aClosedStateSurvivesARestart() throws {
        FailModeState(saved: saved).learn(.allow, protection: .closed)
        let next = FailModeState(saved: saved)
        #expect(next.current.protection == .closed)
        #expect(next.verdict(for: .noBridge) == .deny)
        #expect(try fileSystem.attributes(file).mode == 0o600)
    }

    @Test("a service answer that carries no protection keeps the saved one")
    func aNilProtectionKeepsTheSavedOne() {
        FailModeState(saved: saved).learn(.allow, protection: .closed)
        FailModeState(saved: saved).learn(.denyOnOverload)
        #expect(FailModeState(saved: saved).current == FailMode(.denyOnOverload, protection: .closed))
    }

    @Test("a mode this version does not know replaces the saved one, and allows")
    func anUnknownModeReplacesTheSavedOne() {
        FailModeState(saved: saved).learn(.denyAll)
        FailModeState(saved: saved).learn(.unknown("later"))
        #expect(FailModeState(saved: saved).verdict(for: .noBridge) == .allow)
        #expect(FailModeState(saved: saved).current.setting == .unknown("later"), "kept as it is")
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

    /// F-02, the provider's side: Block Everything saved and the service away, so a flow that waits for no bridge is dropped.
    @Test("a provider with a saved closed state drops a flow while no service is there")
    func aProviderWithAClosedStateDropsTheFlow() async throws {
        guard #available(macOS 15.4, *) else { return }
        FailModeState(saved: saved).learn(.allow, protection: .closed)
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "drop")
        await provider.stopAndWait()
    }

    /// F-02: with nothing saved and the service away, the default still allows, as it did before the saved state.
    @Test("a provider with nothing saved allows a flow while no service is there")
    func aProviderWithNothingSavedAllows() async throws {
        guard #available(macOS 15.4, *) else { return }
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "allow")
        await provider.stopAndWait()
    }
}
