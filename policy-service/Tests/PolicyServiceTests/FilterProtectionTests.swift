import Foundation
import PolicyCore
import PolicyWire
import Synchronization
import Testing

@testable import PolicyService

/// F-02: the protection the filter keeps while the service is away follows what the service enforces (Block Everything first).
struct FilterProtectionTests {
    @Test("the interactive mode is ask, and Block Everything is closed, enforced through the configuration service")
    func protectionFollowsTheEnforcedSettings() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        #expect(await h.configuration.filterProtection() == .ask, "the interactive mode is the default")
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"blockAllTraffic":true}}}"#.utf8)))
        #expect(await h.configuration.filterProtection() == .closed, "Block Everything is closed")
    }

    /// The owner's damaged-state answer: nil until the owner answers the launch question, then the answer, read from the enforced settings.
    @Test("the damaged-state answer is nil until the owner answers, then the answer")
    func damagedStateDefaultFollowsTheSetting() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "allow-all", action: .allow)])
        defer { Task { await h.shutdown() } }
        #expect(await h.configuration.enforcedSettings().filterDamagedStateDefault == nil, "not answered yet")
        let revision = await h.configuration.settings().revision
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{"filterDamagedStateDefault":"block"}}}"#.utf8)))
        #expect(await h.configuration.enforcedSettings().filterDamagedStateDefault == .block)
    }

    /// A filter that starts before the service would otherwise block everything although nothing was to be checked.
    @Test("a protection that is switched off is open, whatever the mode, and Block Everything wins over it")
    func aProtectionThatIsSwitchedOffIsOpen() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        _ = try await h.configuration.apply(
            ConfigurationChange(expectedRevision: await h.configuration.revisions().revision, operations: [.setOperationMode(.silentDeny)]))
        #expect(await h.configuration.filterProtection() == .closed, "Block mode is closed")
        let steps = [
            (#""filterEnabled":false"#, FilterProtection.open), (#""filterEnabled":false,"blockAllTraffic":true"#, .closed),
            // Back on after a while: Block mode holds again.
            (#""filterEnabled":true"#, .closed)
        ]
        for (general, expected) in steps {
            let revision = await h.configuration.settings().revision
            _ = try await h.configuration.updateSettings(
                SettingsChange(expectedRevision: revision, data: Data(#"{"schema":1,"settings":{"general":{\#(general)}}}"#.utf8)))
            #expect(await h.configuration.filterProtection() == expected, "\(general)")
        }
    }

    /// With "Block the connection" a service that went away during a pause took the whole Mac offline, with protection switched off.
    @Test("protection that is switched off blocks nothing without a decision either, and what was chosen for that holds again with it")
    func protectionThatIsOffBlocksNothingWithoutADecision() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let provider = h.connectProvider()
        let report = try WireCoding.encoder.encode(FilterAvailabilityReport())
        let steps: [(general: String, mode: FilterFailMode, protection: FilterProtection)] = [
            (#""filterEnabled":true"#, .denyAll, .ask), (#""filterEnabled":false"#, .allow, .open),
            (#""filterEnabled":false,"blockAllTraffic":true"#, .allow, .closed), (#""filterEnabled":true"#, .denyAll, .ask)
        ]
        for step in steps {
            let settings = Data(#"{"schema":1,"settings":{"general":{"filterFailMode":"denyAll",\#(step.general)}}}"#.utf8)
            let revision = await h.configuration.settings().revision
            _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: revision, data: settings))
            let answer = try await h.providerCall(provider) { $0.filterAvailability(payload: report, withReply: $1) }
            let reply = try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: answer)
            #expect(reply.failMode == step.mode, "\(step.general)")
            #expect(await h.configuration.filterProtection() == step.protection, "\(step.general)")
        }
    }

    /// The filter is called when a pause ends and asks at once, while the settings are still being saved.
    @Test("after a pause the filter hears the protection that is on again, also when that cannot be saved")
    func aPauseThatEndedIsNotOpenAnyMore() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let revision = await h.configuration.settings().revision
        let paused = #"{"schema":1,"settings":{"general":{"filterEnabled":false,"filterResumesAt":"2001-01-01T00:00:00Z"}}}"#
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: revision, data: Data(paused.utf8)))
        #expect(await h.configuration.filterProtection() == .open)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.directory.path)
        let next = await h.configuration.endPauseIfDue()
        let protection = await h.configuration.filterProtection()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path)
        #expect(next != nil, "the end could not be saved and is tried again")
        #expect(protection == .ask)
    }

    /// The filter was on again while the DNS proxy went on letting every blocked name through, until the settings could be saved.
    @Test("after a pause names are blocked again as well, also when its end cannot be saved, and not before")
    func namesAreBlockedAgainAfterAPause() async throws {
        for (end, isOver) in [("2001-01-01T00:00:00Z", true), ("2999-01-01T00:00:00Z", false)] {
            let h = try await ServiceHarness.make()
            defer { Task { await h.shutdown() } }
            let recorder = ChangeRecorder()
            _ = try await h.agentCall(h.connectAgent(receiver: recorder)) { $0.subscribeToChanges(withReply: $1) }
            let paused = #"{"schema":1,"settings":{"general":{"filterEnabled":false,"filterResumesAt":"\#(end)"}}}"#
            _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(paused.utf8)))
            #expect(await !h.configuration.enforcedSettings().blocksNames)
            await h.changes.flush()
            _ = await recorder.waitFor { $0.contains(.settings) }
            recorder.clear()
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.directory.path)
            _ = await h.configuration.endPauseIfDue()
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path)
            #expect(await h.configuration.enforcedSettings().blocksNames == isOver, "\(end)")
            if isOver { #expect(await recorder.waitFor { $0.contains(.settings) }, "the DNS proxy hears of it") }
            // A pause picked now counts, whatever became of the last one.
            let again = #"{"schema":1,"settings":{"general":{"filterEnabled":false}}}"#
            _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 1, data: Data(again.utf8)))
            #expect(await !h.configuration.enforcedSettings().blocksNames)
        }
    }

    @Test("a changed switch or mode answers the filter's open call, so it asks for the protection at once")
    func aChangeWakesTheFilter() async throws {
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .interactive))
        let owner = UUID()
        async let first = coordinator.flowsToEnd(owner: owner) { true }
        try await Task.sleep(for: .milliseconds(50))
        await coordinator.setControls(TrafficControls(blockAllTraffic: true))
        #expect(await first.isEmpty)
        async let second = coordinator.flowsToEnd(owner: owner) { true }
        try await Task.sleep(for: .milliseconds(50))
        try await coordinator.replacePolicy(Policy(rules: [], mode: .silentDeny))
        #expect(await second.isEmpty)
        for isOn in [false, true] {  // switched off for a while, and on again
            async let next = coordinator.flowsToEnd(owner: owner) { true }
            try await Task.sleep(for: .milliseconds(50))
            await coordinator.setControls(TrafficControls(filterEnabled: isOn))
            #expect(await next.isEmpty)
        }
    }

    /// An idle filter asks for nothing, so without a word it kept the old answer and used it when the service went away.
    @Test("what the filter does without the service reaches an idle filter when it changes", arguments: ["filterFailMode", "filterDamagedStateDefault"])
    func aChangedFailModeWakesTheFilter(key: String) async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let owner = UUID()
        let call = Task { await h.coordinator.flowsToEnd(owner: owner) { true } }
        try await Task.sleep(for: .milliseconds(50))
        let value = key == "filterFailMode" ? "denyAll" : "block"
        let settings = #"{"schema":1,"settings":{"general":{"\#(key)":"\#(value)"}}}"#
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(settings.utf8)))
        let isWoken = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                _ = await call.value
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return false
            }
            let first = await group.next()
            await h.coordinator.forgetCalls(owner: owner)
            group.cancelAll()
            return first
        }
        #expect(isWoken == true)
    }

    /// The app asks what to do without the saved state as soon as a filter says that it has none.
    @Test("a filter that lost its saved state is announced, also when an earlier filter had one")
    func aLostSavedStateIsAnnounced() async {
        let changes = ServiceChangeHub()
        let verifier = FilterVerifier(changes: changes)
        verifier.recordAvailability(FilterAvailabilityReport(), failMode: .allow, at: Date(timeIntervalSince1970: 1))
        let announced = Mutex(0)
        changes.observe { kinds in if kinds.contains(.filterVerification) { announced.withLock { $0 += 1 } } }
        var lost = FilterAvailabilityReport()
        lost.savedStatePending = true
        verifier.recordAvailability(lost, failMode: .allow, at: Date(timeIntervalSince1970: 2))
        #expect(announced.withLock { $0 } == 1)
        verifier.recordAvailability(lost, failMode: .allow, at: Date(timeIntervalSince1970: 3))
        #expect(announced.withLock { $0 } == 1, "the same again is no news")
    }
}
