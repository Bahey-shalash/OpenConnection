import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// `TrafficStatsHub` over the one history store: the `history` reply for the behaviours the retired history store's own tests pinned
/// (repeat flows of one process, a report handed over out of order, and the injected clock, DIP-MON-02), and its statistics.
struct TrafficStatsHubTests {
    let now0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400
    let curl = "/usr/bin/curl"
    let safari = "/Applications/Safari.app"
    let app = "/Applications/VSCodium.app/Contents/MacOS/Electron", ssh = "/usr/bin/ssh"
    let scratch = ScratchFolder("service")
    let origin = Date(timeIntervalSince1970: 1_800_000_000)

    func hub(_ clock: ManualClock) throws -> (TrafficStatsHub, URL) {
        let directory = try scratch.privateDirectory()
        return (try TrafficStatsHub(directory: directory, key: SymmetricKey(data: Data(repeating: 8, count: 32)), durable: false, clock: clock), directory)
    }

    func decide(_ hub: TrafficStatsHub, _ id: String, address: String, at: Date) {
        let flow = Flow(
            id: id, process: ProcessIdentity(path: "/Library/Parallels Guest Tools/prltoolsd", instanceID: "process-instance-1"), userID: 501,
            direction: .outgoing, transport: .tcp, remoteAddress: address, remotePort: 443, timestamp: at)
        let decision = ServiceDecision(flowID: id, action: .allow, ruleID: nil, reason: "fixture", hideFromMonitor: false)
        hub.decisionMade(DecisionEvent(flow: flow, decision: decision, source: .policy, at: at))
    }

    /// Owner report from the VM: every new flow of one process is listed, each to a new address.
    @Test("every flow of one process to a new address is listed")
    func everyFlowOfOneProcessToANewAddressIsListed() async throws {
        let clock = ManualClock(now: origin)
        let (hub, directory) = try hub(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        for i in 0..<200 {
            decide(hub, "flow-\(i)", address: "10.211.\(i / 250).\(i % 250)", at: clock.now())
            hub.recordReport(userID: 501, flowID: "flow-\(i)", disposition: .allow, sequence: 1, bytesIn: 20, bytesOut: 10, closed: false)
            clock.advance(by: 1)
        }
        let snapshot = try await hub.historySnapshot(userID: 501)
        #expect(snapshot.connections.count == 200)
        #expect(snapshot.connectionsOpened == 200)
        #expect(Set(snapshot.connections.map(\.descriptor.remoteAddress)).count == 200)
        #expect(snapshot.totalTraffic == TrafficCounter(sent: 2_000, received: 4_000))
    }

    /// A decision stamped earlier but handed over after a later one is still listed (BUG-MON-04 needs no clamp: the store places an
    /// event by its own time).
    @Test("a flow decided earlier but handed over later is listed")
    func aFlowDecidedEarlierButHandedOverLaterIsListed() async throws {
        let clock = ManualClock(now: origin.addingTimeInterval(3))
        let (hub, directory) = try hub(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        decide(hub, "flow-b", address: "10.211.55.6", at: origin.addingTimeInterval(2))
        decide(hub, "flow-aa", address: "10.211.55.7", at: origin.addingTimeInterval(1))
        hub.recordReport(userID: 501, flowID: "flow-b", disposition: .allow, sequence: 1, bytesIn: 1, bytesOut: 1, closed: false)
        hub.recordReport(userID: 501, flowID: "flow-aa", disposition: .allow, sequence: 1, bytesIn: 1, bytesOut: 1, closed: true)
        let snapshot = try await hub.historySnapshot(userID: 501)
        #expect(snapshot.connections.map(\.descriptor.flowID) == ["flow-aa", "flow-b"], "both listed, by start time")
    }

    /// DIP-MON-02: report times are the hub's injected clock, never `Date()`.
    @Test("report times are the injected clocks")
    func reportTimesAreTheInjectedClocks() async throws {
        let clock = ManualClock(now: origin)
        let (hub, directory) = try hub(clock)
        defer { try? FileManager.default.removeItem(at: directory) }
        decide(hub, "f", address: "203.0.113.1", at: clock.now())
        clock.advance(by: 90)
        hub.recordReport(userID: 501, flowID: "f", disposition: .allow, sequence: 1, bytesIn: 4, bytesOut: 3, closed: false)
        var snapshot = try await hub.historySnapshot(userID: 501)
        #expect(snapshot.connections.first?.latest?.observedAt == origin.addingTimeInterval(90))
        clock.advance(by: 10)
        hub.recordReport(userID: 501, flowID: "f", disposition: .allow, sequence: 2, bytesIn: 0, bytesOut: 0, closed: true)
        snapshot = try await hub.historySnapshot(userID: 501)
        #expect(snapshot.connections.first?.latest?.observedAt == origin.addingTimeInterval(100))
        #expect(snapshot.connections.first?.latest?.closed == true)
        #expect(snapshot.totalTraffic == TrafficCounter(sent: 3, received: 4))
    }

    @Test("an erase of an unusable store says so")
    func anEraseOfAnUnusableStoreSaysSo() async throws {
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let traffic = directory.appendingPathComponent("traffic")
        try FileManager.default.createDirectory(at: traffic, withIntermediateDirectories: true)
        try Data("not a store".utf8).write(to: traffic.appendingPathComponent("traffic.snapshot"))
        let hub = try TrafficStatsHub(directory: traffic, key: SymmetricKey(data: Data(repeating: 5, count: 32)), durable: false)
        await #expect(throws: ServiceError.statisticsUnavailable(rollback: false), "an unusable store was erased") {
            _ = try await hub.eraseHistory(EraseHistoryRequest())
        }
        await #expect(throws: ServiceError.statisticsUnavailable(rollback: false), "an unusable store answered") {
            _ = try await hub.destinations(viewer: 501, includeOtherUsers: false, TrafficDestinationsQuery())
        }
    }
}
