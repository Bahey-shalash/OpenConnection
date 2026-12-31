@testable import OpenConnectionKit
import Foundation
import Testing

/// The activation screen's model: what it asks the activator for and how it shows the answers.
@MainActor struct ActivationModelTests {
    @Test("the stub activator never activates and records every request")
    func stubActivatorNeverActivatesAndRecordsEveryRequest() async {
        let stub = StubSystemExtensionActivator()
        let m = ActivationModel(activator: stub)
        #expect(!m.canRunFilter)
        for c in ActivationComponent.allCases { if case .unavailable = m.state(c) {} else { Issue.record("expected unavailable for \(c)") } }
        await m.activate(.filterExtension)
        await m.deactivate(.dnsProxy)
        #expect(stub.requests.count == 2)
        #expect(stub.requests[0].1)
        #expect(!stub.requests[1].1)
        #expect(m.log.count == 4)
        #expect(m.busy.isEmpty)
    }

    @Test("an activator's states reach the model and uninstalling clears every component")
    func activatorStatesReachTheModelAndUninstallClearsEveryComponent() async {
        @MainActor final class Fake: SystemExtensionActivating {
            var active: Set<ActivationComponent> = []
            func state(of c: ActivationComponent) -> ActivationState { active.contains(c) ? .active : .notInstalled }
            func activate(_ c: ActivationComponent) async -> ActivationState {
                active.insert(c)
                return .active
            }
            func deactivate(_ c: ActivationComponent) async -> ActivationState {
                active.remove(c)
                return .notInstalled
            }
            var profileChanges: [String?] = []
            func activeProfileDidChange(_ id: String?) { profileChanges.append(id) }
            var uninstalls = 0
            func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String {
                uninstalls += 1
                active.removeAll()
                return "Removed."
            }
        }
        let fake = Fake()
        let m = ActivationModel(activator: fake)
        #expect(!m.canRunFilter)
        for c in ActivationComponent.allCases { await m.activate(c) }
        #expect(m.canRunFilter, "the optional packet filter extension is not needed")
        await m.deactivate(.policyDaemon)
        #expect(!m.canRunFilter)
        await m.uninstallAll()
        #expect(fake.uninstalls == 1)
        #expect(ActivationComponent.allCases.allSatisfy { m.state($0) == .notInstalled }, "uninstall clears every component, installed or not")
        #expect(m.log.last == "Removed.")
    }

    @Test("turning on protection asks for every needed part once and leaves the optional one alone")
    func turningOnProtectionAsksForEveryNeededPartOnce() async {
        let stub = StubSystemExtensionActivator()
        await ActivationModel(activator: stub).activateRequired()
        #expect(stub.requests.map(\.0) == ActivationComponent.allCases)
        #expect(stub.requests.map(\.1) == [true, true, true])
    }

    /// Every part is on as far as macOS says.
    private final class Listed: SystemExtensionActivating {
        var restarts: [ActivationComponent] = []
        var afterRestart = ActivationState.active
        var listed = ActivationState.active
        /// What the next look at macOS finds, when it finds something else than before.
        var found: ActivationState?
        func refreshState() async { listed = found ?? listed }
        func state(of c: ActivationComponent) -> ActivationState { listed }
        func activate(_ c: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ c: ActivationComponent) async -> ActivationState { .notInstalled }
        func restart(_ c: ActivationComponent) async -> ActivationState {
            restarts.append(c)
            return afterRestart
        }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }

    @Test(
        "the part that does not answer is not shown as active, whatever macOS lists",
        arguments: [
            (.noService, .policyDaemon), (.filterMissing, .filterExtension), (.namesUnchecked, .dnsProxy), (.starting, nil), (.off, nil), (.protected, nil)
        ] as [(ProtectionState, ActivationComponent?)])
    func partThatDoesNotAnswerIsNotShownAsActive(protection: ProtectionState, silent: ActivationComponent?) {
        let m = ActivationModel(activator: Listed())
        for c in ActivationComponent.allCases { #expect(m.shownState(c, protection: protection) == (c == silent ? .notAnswering : .active)) }
    }

    @Test("a part that is not installed is shown as such, not as one that does not answer")
    func partThatIsNotInstalledIsShownAsSuch() {
        let m = ActivationModel(activator: NotYetRequestedActivator())
        #expect(m.shownState(.policyDaemon, protection: .noService) == .notInstalled)
    }

    @Test("a part that was just turned on is not called silent before it had time to answer, and holds nothing up")
    func partJustTurnedOnGetsTimeToAnswer() async {
        let m = ActivationModel(activator: Listed())
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        m.waitForAnswer = { _ in for await _ in answers { return } }
        await m.activate(.dnsProxy)
        #expect(m.busy.isEmpty)
        #expect(m.shownState(.dnsProxy, protection: .namesUnchecked) == .active)
        answer.yield()
        for _ in 0..<1000 where m.shownState(.dnsProxy, protection: .namesUnchecked) == .active { await Task.yield() }
        #expect(m.shownState(.dnsProxy, protection: .namesUnchecked) == .notAnswering)
    }

    /// macOS takes a DNS proxy's place within a second of its start, when another app has one too.
    @Test("a DNS proxy that was just turned on or started again is looked at once more after it had time to answer")
    func aDNSProxyIsLookedAtAgain() async {
        let listed = Listed()
        let m = ActivationModel(activator: listed)
        listed.found = .unavailable("taken")
        m.waitForAnswer = { _ in }
        await m.restart(.dnsProxy)
        #expect(m.state(.dnsProxy) == .unavailable("taken"))

        listed.listed = .active
        await m.activate(.dnsProxy)
        for _ in 0..<1000 where m.state(.dnsProxy) == .active { await Task.yield() }
        #expect(m.state(.dnsProxy) == .unavailable("taken"))
    }

    @Test("a restart keeps the part busy until it answers")
    func restartKeepsThePartBusyUntilItAnswers() async {
        let listed = Listed()
        let m = ActivationModel(activator: listed)
        var seen: [ActivationState] = []
        m.waitForAnswer = { c in
            #expect(m.busy == [c])
            seen.append(m.shownState(c, protection: .noService))
        }
        await m.restart(.policyDaemon)
        #expect(listed.restarts == [.policyDaemon])
        #expect(seen == [.requested])
        #expect(m.busy.isEmpty)
        #expect(m.state(.policyDaemon) == .active)

        listed.afterRestart = .failed("refused")
        await m.restart(.policyDaemon)
        #expect(seen.count == 1, "nothing to wait for")
        #expect(m.state(.policyDaemon) == .failed("refused"))
    }

    @Test("a silent service is started again only while macOS lists it as on")
    func silentServiceIsStartedAgainOnlyWhileListed() async {
        let listed = Listed()
        let m = ActivationModel(activator: listed)
        await m.repairService()
        #expect(listed.restarts == [.policyDaemon])
        // Turned off in System Settings while the app runs.
        listed.listed = .awaitingUserApproval
        await m.repairService()
        #expect(listed.restarts == [.policyDaemon])
    }

    @Test("a part turned off while its restart waits for an answer is not shown as on")
    func partTurnedOffDuringItsRestartIsNotShownAsOn() async {
        let listed = Listed()
        let m = ActivationModel(activator: listed)
        m.waitForAnswer = { _ in listed.listed = .notInstalled }
        await m.restart(.filterExtension)
        #expect(m.state(.filterExtension) == .notInstalled)
    }
}
