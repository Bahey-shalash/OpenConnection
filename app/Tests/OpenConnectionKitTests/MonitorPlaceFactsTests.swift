import Foundation
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// What the place inspector works out from the places chosen on the map.
@Suite(.publicSuffixList)
@MainActor struct MonitorPlaceFactsTests {
    private func marker(_ id: String, connections: Int = 1, bytesIn: UInt64 = 1, bytesOut: UInt64 = 2, location: TrafficLocation = .unknown) -> GeoMarker {
        GeoMarker(
            id: id, location: location, title: "place-" + id, connections: connections, active: 0, allowed: 0, denied: 0, bytesIn: bytesIn, bytesOut: bytesOut,
            lastSeen: MonitorFakes.t0)
    }

    @Test("the place inspector adds up the chosen places")
    func placeInspectorAddsUpTheChosenPlaces() {
        let facts = MonitorPlaceFacts(
            markers: [marker("a", connections: 2), marker("b", connections: 3), marker("c", connections: 100)], selection: ["a", "b"],
            records: (0..<7).map { MonitorFakes.connection("\($0)", process: "/bin/p\($0)") })
        #expect(facts.chosen.map(\.id) == ["a", "b"])
        #expect(facts.connections == 5)
        #expect(facts.sent == 4)
        #expect(facts.received == 2)
        #expect(facts.topProcesses.count == 5)
        #expect(facts.title == tr("%lld places", count: 2))
        #expect(!facts.isLocalNetwork)
    }

    @Test("one place is titled by its name and the local network is marked")
    func onePlaceIsTitledByItsNameAndTheLocalNetworkIsMarked() {
        let facts = MonitorPlaceFacts(markers: [marker("a", location: .local)], selection: ["a"], records: [])
        #expect(facts.title == "place-a")
        #expect(facts.isLocalNetwork)
    }

    @Test("the inspector says when its bytes reach back before the chosen time range")
    func bytesFromBeforeTheRangeAreSaid() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func connection(openSince seconds: TimeInterval) -> MonitorConnection {
            MonitorConnection(id: "a", processPath: "/bin/a", remoteAddress: "192.168.1.1", firstSeen: now.addingTimeInterval(-seconds))
        }
        #expect([connection(openSince: 900)].beganBefore(.fiveMinutes, now: now))
        #expect(![connection(openSince: 100)].beganBefore(.fiveMinutes, now: now))
        #expect(![connection(openSince: 900)].beganBefore(.all, now: now))
    }
}
