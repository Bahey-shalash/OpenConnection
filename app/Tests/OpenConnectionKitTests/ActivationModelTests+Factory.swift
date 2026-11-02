import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The activation controller is built on the user's first request, and a profile switch never builds it.
extension ActivationModelTests {
    @Test("the controller is built only on the user's first request")
    func controllerIsBuiltOnlyOnTheUsersFirstRequest() async {
        var built = 0
        let m = ActivationModel(
            activator: StubSystemExtensionActivator(),
            factory: {
                built += 1
                return StubSystemExtensionActivator(reason: "built on request")
            })
        #expect(built == 0)
        #expect(m.hasDeferredController)
        for c in ActivationComponent.allCases { #expect(m.state(c) == .notInstalled) }
        m.refresh()
        #expect(built == 0, "refreshing status never creates the controller")
        await m.activate(.filterExtension)
        #expect(built == 1)
        #expect(m.state(.filterExtension) == .unavailable("built on request"))
        await m.deactivate(.dnsProxy)
        #expect(built == 1)
    }

    @Test("the graph installs the factory lazily")
    func graphInstallsTheFactoryLazily() async {
        let model = AppGraph.testing()
        var built = 0
        model.activation.setFactory {
            built += 1
            return StubSystemExtensionActivator()
        }
        #expect(built == 0)
        #expect(model.activation.state(.dnsProxy) == .notInstalled)
        await model.activation.activate(.dnsProxy)
        #expect(built == 1)
    }

    @Test("the model forwards profile changes only after the controller exists")
    func modelForwardsProfileChangesOnlyAfterTheControllerExists() async {
        let stub = StubSystemExtensionActivator()
        var built = 0
        let m = ActivationModel(
            activator: stub,
            factory: {
                built += 1
                return stub
            })
        m.activeProfileDidChange("a")
        #expect(stub.profileChanges.isEmpty)
        #expect(built == 0, "a profile switch never builds the controller")
        await m.activate(.dnsProxy)
        m.activeProfileDidChange("b")
        #expect(stub.profileChanges == ["b"])
        let model = AppGraph.testing(activator: stub)
        model.store.activeProfileID = nil
        let p = Profile(id: "p1", name: "P")
        try? model.store.addProfile(p)
        model.store.activeProfileID = "p1"
        model.store.activeProfileID = nil
        #expect(stub.profileChanges.suffix(2) == ["p1", nil])
    }
}
