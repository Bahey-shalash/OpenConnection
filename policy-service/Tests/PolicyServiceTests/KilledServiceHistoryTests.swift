import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// A service that is killed, or loses power, closes nothing in the history.
struct KilledServiceHistoryTests {
    private let scratch = ScratchFolder("killed-service")

    /// The next service on the files of `rig`, with the filter connected anew.
    private func restart(_ rig: FeedRig) throws -> (hub: TrafficStatsHub, session: ProviderFlowSession) {
        let hub = try TrafficStatsHub(
            directory: rig.directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 3, count: 32)), durable: false,
            clock: rig.clock)
        let coordinator = try PolicyCoordinator(policy: Policy(rules: [], mode: .silentAllow), clock: rig.clock, observer: hub)
        return (hub, ProviderFlowSession(admission: coordinator, flowResolver: .ownProcess, traffic: hub))
    }

    @Test("the connections of a service that was killed do not show as open for days")
    func theConnectionsOfAKilledServiceAreNotOpen() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let id = UUID()
        try await rig.admit(id)
        try await rig.report(id, sequence: 1, sent: 5, received: 5)
        #expect(try await rig.rows().map(\.closedAt) == [nil])
        rig.clock.advance(by: 3_600)
        let next = try restart(rig)
        #expect(try await next.hub.overview(userID: rig.user).activeConnections == 0)
        let rows = try await #require(next.hub.wholeHistory()).connections(limit: 10, scope: .user(rig.user))
        #expect(rows.map(\.closedAt) == [1_800_000_000], "it ended when it was last heard of, as far as anybody knows")
    }

    @Test("a connection that outlives a killed service stays one open row, and its bytes go on")
    func aConnectionThatOutlivesAKilledServiceStaysOpen() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let (running, ended) = (UUID(), UUID())
        for id in [running, ended] {
            try await rig.admit(id)
            try await rig.report(id, sequence: 1, sent: 100, received: 1_000)
        }
        _ = try await rig.rows()
        rig.clock.advance(by: 60)
        let next = try restart(rig)
        try await rig.admit(running, running: .allowed, over: next.session)
        try await rig.report(running, sequence: 1, sent: 120, received: 1_200, over: next.session)
        try await rig.report(running, sequence: 2, sent: 150, received: 1_500, over: next.session)
        let history = try #require(try await next.hub.wholeHistory())
        let rows = history.connections(limit: 10, scope: .user(rig.user))
        #expect(rows.count == 2)
        #expect(rows.filter { $0.closedAt == nil }.map(\.connectionID) == [running.uuidString])
        #expect(rows.first { $0.connectionID == running.uuidString }?.bytesIn == 1_300)
        #expect(history.counters(.all).connections == 2)
    }
}
