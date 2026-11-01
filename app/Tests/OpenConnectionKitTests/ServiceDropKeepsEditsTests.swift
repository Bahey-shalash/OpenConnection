import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// What happens to an edit made while the app has lost the service and reconnects.
@MainActor final class ServiceDropKeepsEditsTests: XCTestCase {
    /// Pins invariants.md X30: after a failed request the app reconnects after three seconds, and it starts out knowing no service.
    func testTheConnectionRetriesAfterThreeSeconds() {
        let connection = ServiceConnection()
        XCTAssertEqual(connection.retryDelay, 3)
        XCTAssertFalse(connection.reconnectAutomatically, "only the installed-service setup turns the retry on")
        XCTAssertTrue(connection.useInstalledService(team: "ABCDE12345"))
        XCTAssertTrue(connection.reconnectAutomatically)
    }

    /// Pins invariants.md X48 and K17 (BUG-MDL-04): an edit made while the service is away is refused, and the service's rules stay shown.
    func testAnEditMadeWhileTheServiceIsAwayIsRefused() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let model = AppGraph.testing(notifier: RecordingNotifier())
        try model.store.add(domainRule(.allow, "local.example.com", id: "local"))
        await model.store.attach(backend)
        XCTAssertTrue(model.store.isRemote)
        // A failed poll while the connection is being re-established reaches the model as "no client": the path ServiceConnection takes.
        model.service.reconnecting = true
        model.service.onClient?(nil)
        XCTAssertTrue(model.store.isRemote, "the service's snapshot stays on screen")
        XCTAssertTrue(model.store.mirror.serviceAway)
        XCTAssertEqual(model.store.rules.map(\.id), ["remote"])
        XCTAssertThrowsError(try model.store.add(domainRule(.deny, "while-away.example.com", id: "away"))) {
            XCTAssertEqual($0 as? StoreError, .invalid(RuleRepository.serviceAwayMessage))
        }
        XCTAssertThrowsError(try model.store.delete(ruleIDs: ["remote"]))
        XCTAssertThrowsError(try model.store.addProfile(Profile(id: "p", name: "Away")))
        XCTAssertEqual(model.store.rules.map(\.id), ["remote"])
        // The reconnect attaches again: the service's rules, no local file in between, and edits work.
        await model.store.attach(backend)
        XCTAssertFalse(model.store.mirror.serviceAway)
        XCTAssertNoThrow(try model.store.add(domainRule(.deny, "after.example.com", id: "after")))
        await model.store.flushRemote()
        let service = await backend.configuration.policy.rules.map(\.id)
        XCTAssertEqual(Set(service), ["remote", "after"])
        XCTAssertNil(model.store.rule("away"))
        // Leaving service mode for good returns to the local file as it was before the first attach.
        model.store.detach()
        XCTAssertFalse(model.store.isRemote)
        XCTAssertEqual(model.store.rules.map(\.id), ["local"])
    }

    /// Without a retry (a failed first connection or an explicit disconnect) the store goes back to the local file at once.
    func testALostServiceWithoutARetryReturnsToTheLocalConfiguration() async throws {
        let backend = FakeBackend(rules: [domainRule(.deny, "remote.example.com", id: "remote")])
        await backend.setPush(false)
        let model = AppGraph.testing(notifier: RecordingNotifier())
        try model.store.add(domainRule(.allow, "local.example.com", id: "local"))
        await model.store.attach(backend)
        model.service.onClient?(nil)
        XCTAssertFalse(model.store.isRemote)
        XCTAssertFalse(model.store.mirror.serviceAway)
        XCTAssertEqual(model.store.rules.map(\.id), ["local"])
    }
}
