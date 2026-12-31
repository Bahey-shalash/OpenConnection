import Foundation
import NetworkExtension
import PolicyWire
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The fail mode across a restart of the extension, on the in-memory file system. Two states on one file stand for two runs.
struct SavedFailModeTests {
    private static let damagedCopies = ["", "denyall", "{", #"{"protection":"sometimes","failMode":"allow"}"#, "long"]
    private let file = URL(fileURLWithPath: "/data/filter-fail-mode")
    private let fileSystem = InMemoryFileSystem()
    private let damagedDefaultFile = URL(fileURLWithPath: "/data/filter-damaged-state-default")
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

    /// F-02, owner decision: a damaged copy starts by allowing until the service answers, by default.
    @Test("a damaged saved state with the default setting allows until the service answers", arguments: SavedFailModeTests.damagedCopies)
    func aDamagedSavedStateWithTheDefaultAllows(content: String) {
        fileSystem.seed(file, Data((content == "long" ? String(repeating: "x", count: 300) : content).utf8))
        let state = FailModeState(saved: saved)
        #expect(state.current == .allowAlways, "the default start allows")
        #expect(state.verdict(for: .noBridge) == .allow)
        #expect(state.verdict(for: .bridgeFailed) == .allow)
        // A valid answer from the service replaces the damaged copy.
        state.learn(.allow, protection: .closed)
        #expect(FailModeState(saved: saved).current.protection == .closed, "the next answer replaces the damaged copy")
    }

    /// F-02, owner decision: with `block` chosen, a damaged copy blocks until the service answers.
    @Test("a damaged saved state with the block setting blocks until the service answers", arguments: SavedFailModeTests.damagedCopies)
    func aDamagedSavedStateWithTheBlockSettingBlocks(content: String) {
        fileSystem.seed(file, Data((content == "long" ? String(repeating: "x", count: 300) : content).utf8))
        fileSystem.seed(damagedDefaultFile, Data("block".utf8))
        let state = FailModeState(saved: saved)
        #expect(state.current == FailMode(.denyAll, protection: .closed), "the block start")
        #expect(state.verdict(for: .noBridge) == .deny)
        #expect(state.verdict(for: .bridgeFailed) == .deny)
    }

    /// A word the file does not hold, or an unreadable one, is the default: allow.
    @Test("an unknown or damaged damaged-state default is allow", arguments: ["", "askFirst", "BLOCK"])
    func anUnknownDamagedDefaultIsAllow(word: String) {
        fileSystem.seed(file, Data("{".utf8))
        fileSystem.seed(damagedDefaultFile, Data(word.utf8))
        #expect(FailModeState(saved: saved).verdict(for: .noBridge) == .allow)
    }

    /// F-02, owner decision: a valid saved closed state (Block Everything or Silent Deny) denies unanswered flows with either setting.
    @Test("a valid saved closed state denies with either damaged-state default", arguments: [FilterDamagedDefault.allow, .block])
    func aValidClosedStateDeniesWithEitherDefault(damagedDefault: FilterDamagedDefault) {
        FailModeState(saved: saved).learn(.allow, protection: .closed, damagedDefault: damagedDefault)
        fileSystem.seed(damagedDefaultFile, Data(damagedDefault.rawValue.utf8))
        let next = FailModeState(saved: saved)
        #expect(next.current == FailMode(.allow, protection: .closed), "the saved closed state is kept")
        #expect(next.verdict(for: .noBridge) == .deny)
        #expect(next.verdict(for: .bridgeFailed) == .deny)
        #expect(next.verdict(for: .silentService) == .deny)
    }

    /// F-02, owner addition: a damaged file with no answer yet allows, and flags that the owner must be asked once at launch.
    @Test("a damaged saved state with no answer yet allows and sets the pending prompt flag")
    func aDamagedStateWithNoAnswerAllowsAndIsPending() {
        fileSystem.seed(file, Data("{".utf8))
        let state = FailModeState(saved: saved)
        #expect(state.current == .allowAlways, "allow until the owner answers")
        #expect(state.verdict(for: .noBridge) == .allow)
        #expect(state.savedStatePending, "the launch question is pending")
        #expect(state.takeReport().savedStatePending == true, "the app is told")
    }

    /// An answer that changes nothing was not saved, so the copy stayed damaged and every later start began without one.
    @Test("the first answer of the service replaces a damaged copy, also when it changes nothing")
    func theFirstAnswerRepairsTheCopy() throws {
        fileSystem.seed(file, Data("{".utf8))
        FailModeState(saved: saved).learn(.allow, protection: .open)
        #expect(saved.load() == .valid(SavedFailMode.Record(protection: .open, setting: .allow)))
        #expect(!FailModeState(saved: saved).savedStatePending)
    }

    /// The service repeats its answer, but only a change was saved: after a full disk, the next start began with the old state.
    @Test("a state that could not be saved is saved with the next answer")
    func aFailedSaveIsRepeated() {
        let state = FailModeState(saved: saved)
        for url in [file, damagedDefaultFile] { fileSystem.failNext(.replace, at: url) }
        state.learn(.denyAll, protection: .closed, damagedDefault: .block)
        #expect(state.current == FailMode(.denyAll, protection: .closed))
        #expect(saved.load() == .none)
        #expect(saved.loadDamagedDefault() == nil)
        state.learn(.denyAll, protection: .closed, damagedDefault: .block)
        #expect(saved.load() == .valid(SavedFailMode.Record(protection: .closed, setting: .denyAll)))
        #expect(saved.loadDamagedDefault() == .block)
    }

    /// Answering clears the pending flag and is kept, so the question is not asked again. It applies when the copy is damaged once more.
    @Test("an answer clears the pending flag and is kept for the next start")
    func anAnswerClearsThePendingFlag() {
        fileSystem.seed(file, Data("{".utf8))
        let first = FailModeState(saved: saved)
        first.learn(.allow, damagedDefault: .block)
        #expect(!first.savedStatePending)
        #expect(first.takeReport().savedStatePending == nil)
        fileSystem.seed(file, Data("{".utf8))
        let next = FailModeState(saved: saved)
        #expect(!next.savedStatePending, "not asked again")
        #expect(next.verdict(for: .noBridge) == .deny, "the block answer applies to the next damaged copy")
    }

    /// Once the service has answered, the owner's answer never turns a reported closed state into an allow.
    @Test("an answer after the service reported closed keeps it closed")
    func anAnswerDoesNotOverrideAServiceClosedState() {
        fileSystem.seed(file, Data("{".utf8))
        let state = FailModeState(saved: saved)
        state.learn(.allow, protection: .closed)
        state.learn(.allow, damagedDefault: .allow)
        #expect(state.current.protection == .closed)
        #expect(state.verdict(for: .noBridge) == .deny)
    }

    /// The owner's choice is saved beside the state, so it still applies to a damaged copy after a restart.
    @Test("the damaged-state default is kept for the next start")
    func theDamagedDefaultIsKept() {
        FailModeState(saved: saved).learn(.allow, damagedDefault: .block)
        fileSystem.seed(file, Data("{".utf8))
        #expect(FailModeState(saved: saved).verdict(for: .noBridge) == .deny)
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
        let clock = ManualClock()
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], clock: clock, failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        await provider.outlastTheHold(clock)
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "drop")
        await provider.stopAndWait()
    }

    /// F-02, the provider's side: Block Everything saved and the service away, so a flow that waits for no bridge is dropped.
    @Test("a provider with a saved closed state drops a flow while no service is there")
    func aProviderWithAClosedStateDropsTheFlow() async throws {
        guard #available(macOS 15.4, *) else { return }
        FailModeState(saved: saved).learn(.allow, protection: .closed)
        let clock = ManualClock()
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], clock: clock, failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        await provider.outlastTheHold(clock)
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "drop")
        await provider.stopAndWait()
    }

    /// F-02: with nothing saved and the service away, the default still allows, as it did before the saved state.
    @Test("a provider with nothing saved allows a flow while no service is there")
    func aProviderWithNothingSavedAllows() async throws {
        guard #available(macOS 15.4, *) else { return }
        let clock = ManualClock()
        let provider = RecordingFilterProvider(
            bridges: [FakeDecisionBridge(startError: XPCBridgeError.notReady)], clock: clock, failMode: FailModeState(saved: saved))
        try await provider.startAndWaitForBridge()
        await provider.outlastTheHold(clock)
        #expect(FilterDataProviderTests().outcome(provider, FilterDataProviderTests().socketFlow()).returned == "allow")
        await provider.stopAndWait()
    }
}
