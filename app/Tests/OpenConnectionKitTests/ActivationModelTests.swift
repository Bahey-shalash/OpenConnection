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
            func uninstallAll() async -> String {
                uninstalls += 1
                active.removeAll()
                return "Removed."
            }
        }
        let fake = Fake()
        let m = ActivationModel(activator: fake)
        #expect(!m.canRunFilter)
        for c in ActivationComponent.allCases where c.required { await m.activate(c) }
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
        #expect(stub.requests.map(\.0) == ActivationComponent.allCases.filter(\.required))
        #expect(stub.requests.map(\.1) == [true, true, true])
    }
}
