import XCTest
@testable import OpenConnectionKit

@MainActor final class ActivationTests: XCTestCase {
    func testStubNeverActivatesAndRecordsRequests() async {
        let stub = StubSystemExtensionActivator()
        let m = ActivationModel(activator: stub)
        XCTAssertFalse(m.canRunFilter)
        for c in ActivationComponent.allCases { if case .unavailable = m.state(c) {} else { XCTFail("expected unavailable for \(c)") } }
        await m.activate(.filterExtension)
        await m.deactivate(.dnsProxy)
        XCTAssertEqual(stub.requests.count, 2)
        XCTAssertTrue(stub.requests[0].1)
        XCTAssertFalse(stub.requests[1].1)
        XCTAssertEqual(m.log.count, 4)
        XCTAssertTrue(m.busy.isEmpty)
    }
    func testCustomActivatorStatesFlowThrough() async {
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
        XCTAssertFalse(m.canRunFilter)
        for c in ActivationComponent.allCases where c.required { await m.activate(c) }
        XCTAssertTrue(m.canRunFilter, "the optional packet filter extension is not needed")
        await m.deactivate(.policyDaemon)
        XCTAssertFalse(m.canRunFilter)
        await m.uninstallAll()
        XCTAssertEqual(fake.uninstalls, 1)
        XCTAssertTrue(ActivationComponent.allCases.allSatisfy { m.state($0) == .notInstalled }, "uninstall clears every component, installed or not")
        XCTAssertEqual(m.log.last, "Removed.")
    }
}
