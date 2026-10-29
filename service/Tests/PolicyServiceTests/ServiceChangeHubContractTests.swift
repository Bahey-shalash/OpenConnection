import XCTest
import Foundation
@testable import PolicyService
import PolicyWire

/// Coalescing and ordering of change notifications.
final class ServiceChangeHubContractTests: XCTestCase {
    /// Pins invariants.md X29: kinds are sorted by name in each notification, the sequence has no gaps, a burst coalesces, and the state
    /// is computed per user at delivery.
    func testBurstsCoalesceWithSortedKindsAndAGapFreeSequence() async {
        let hub = ServiceChangeHub()
        hub.setStateProvider { principal in
            ChangeState(revisions: ConfigurationRevisions(revision: 1, settingsRevision: 0), activeProfileID: nil, pendingPromptCount: Int(principal.userID))
        }
        let received = LockedBox<[ChangeNotification]>([])
        let alice = AgentPrincipal(userID: 501, sessionID: "audit-session:1")
        let bob = AgentPrincipal(userID: 502, sessionID: "audit-session:2")
        let bobs = LockedBox<[ChangeNotification]>([])
        hub.subscribe(principal: alice) { data in
            if let value = try? WireCoding.decoder.decode(ChangeNotification.self, from: data) { received.mutate { $0.append(value) } }
        }
        hub.subscribe(principal: bob) { data in
            if let value = try? WireCoding.decoder.decode(ChangeNotification.self, from: data) { bobs.mutate { $0.append(value) } }
        }
        let kinds = ChangeKind.allCases
        for index in 0..<200 { hub.publish([kinds[index % kinds.count], kinds[(index * 3) % kinds.count]]) }
        await hub.flush()
        let notes = received.value
        XCTAssertFalse(notes.isEmpty)
        XCTAssertLessThan(notes.count, 200, "a burst coalesces")
        XCTAssertEqual(notes.map(\.sequence), Array(1...UInt64(notes.count)), "one sequence number per notification, no gaps")
        for note in notes { XCTAssertEqual(note.kinds, note.kinds.sorted(), "kinds sorted by name") }
        XCTAssertEqual(Set(notes.flatMap(\.kinds)), Set(kinds), "nothing published is lost")
        XCTAssertEqual(Set(notes.map { $0.state?.pendingPromptCount }), [501])
        XCTAssertEqual(bobs.value.map(\.sequence), notes.map(\.sequence), "every subscriber gets the same notifications")
        XCTAssertEqual(Set(bobs.value.map { $0.state?.pendingPromptCount }), [502], "state is computed for each user")
        XCTAssertEqual(hub.lastSequence, UInt64(notes.count))
        // Nothing is replayed to a subscriber that joins later.
        let late = LockedBox(0)
        hub.subscribe(principal: alice) { _ in late.mutate { $0 += 1 } }
        await hub.flush()
        XCTAssertEqual(late.value, 0)
    }
}
