import XCTest
import PolicyCore
@testable import OpenConnectionKit

/// What happens to an edit made while the app has lost the service and reconnects.
@MainActor final class ServiceDropKeepsEditsTests: XCTestCase {
    /// Pins invariants.md X30: after a failed request the app reconnects after three seconds, and it starts out knowing no service.
    func testTheConnectionRetriesAfterThreeSeconds() {
        let connection = ServiceConnection()
        XCTAssertEqual(connection.retryDelay, .seconds(3))
        XCTAssertFalse(connection.reconnectAutomatically, "only the installed-service setup turns the retry on")
        XCTAssertTrue(connection.useInstalledService(team: "ABCDE12345"))
        XCTAssertTrue(connection.reconnectAutomatically)
    }

    /// Pins invariants.md X48 and K17 (BUG-MDL-04): an edit made while the service is away should be held or refused, not lost.
    func testAnEditMadeWhileTheServiceIsAwayShouldBeHeldOrRefused() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let model = AppModel(notifier: RecordingNotifier())
        await model.store.attach(backend)
        XCTAssertTrue(model.store.isRemote)
        // A failed poll reaches the model as "no client": the same path ServiceConnection takes.
        model.service.onClient?(nil)
        XCTAssertFalse(model.store.isRemote, "today a failed poll switches the store to local mode")
        var refused = false
        do { try model.store.add(domainRule(.deny, "while-away.example.com", id: "away")) } catch { refused = true }
        await model.store.attach(backend)
        let service = await backend.configuration.policy.rules.map(\.id)
        let kept = service.contains("away") || model.store.rules.contains { $0.id == "away" }
        XCTExpectFailure("BUG-MDL-04: the edit is accepted into the local copy, which the reconnect then replaces with the service's rules") {
            XCTAssertTrue(refused || kept, "the edit was accepted and is now gone")
        }
    }
}
