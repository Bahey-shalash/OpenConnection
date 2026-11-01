import Foundation
import PolicyWire
import Testing

@testable import PolicyService

/// Coalescing and ordering of change notifications.
struct ServiceChangeHubTests {
    /// Pins invariants.md X29: kinds are sorted by name in each notification, the sequence has no gaps, a burst coalesces, and the state
    /// is computed per user at delivery.
    @Test("bursts coalesce with sorted kinds and a gap-free sequence")
    func burstsCoalesceWithSortedKindsAndAGapFreeSequence() async {
        let hub = ServiceChangeHub()
        hub.setStateProvider { principal in
            ChangeState(revisions: ConfigurationRevisions(revision: 1, settingsRevision: 0), activeProfileID: nil, pendingPromptCount: Int(principal.userID))
        }
        let received = GuardedValue<[ChangeNotification]>([])
        let alice = AgentPrincipal(userID: 501, sessionID: "audit-session:1")
        let bob = AgentPrincipal(userID: 502, sessionID: "audit-session:2")
        let bobs = GuardedValue<[ChangeNotification]>([])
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
        #expect(!notes.isEmpty)
        #expect(notes.count < 200, "a burst coalesces")
        #expect(notes.map(\.sequence) == Array(1...UInt64(notes.count)), "one sequence number per notification, no gaps")
        for note in notes { #expect(note.kinds == note.kinds.sorted(), "kinds sorted by name") }
        #expect(Set(notes.flatMap(\.kinds)) == Set(kinds), "nothing published is lost")
        #expect(Set(notes.map { $0.state?.pendingPromptCount }) == [501])
        #expect(bobs.value.map(\.sequence) == notes.map(\.sequence), "every subscriber gets the same notifications")
        #expect(Set(bobs.value.map { $0.state?.pendingPromptCount }) == [502], "state is computed for each user")
        #expect(hub.lastSequence == UInt64(notes.count))
        // Nothing is replayed to a subscriber that joins later.
        let late = GuardedValue(0)
        hub.subscribe(principal: alice) { _ in late.mutate { $0 += 1 } }
        await hub.flush()
        #expect(late.value == 0)
    }
}
