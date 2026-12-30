import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import EndpointSecurityPlatform

struct ProcessLifecycleRelayTests {
    @Test("relay batches in order and respects the batch limit")
    func relayBatchesInOrderAndRespectsTheBatchLimit() async throws {
        let sender = RecordingSender()
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 100, batchSize: 10)
        for n in 1...25 { relay.submit(exitEvent(Int32(n))) }
        let delivered = await relay.flush()
        #expect(delivered)
        #expect(sender.batches.map(\.events.count) == [10, 10, 5])
        #expect(sender.all.map { $0.auditToken } == (1...25).map { FakeAuditToken.make(Int32($0)) })
        #expect(relay.statistics.sent == 25)
        #expect(relay.statistics.buffered == 0)
    }

    @Test("full buffer drops the oldest and the next batch reports the loss")
    func fullBufferDropsTheOldestAndTheNextBatchReportsTheLoss() async throws {
        let sender = RecordingSender()
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 5, batchSize: 100)
        for n in 1...8 { relay.submit(exitEvent(Int32(n))) }
        #expect(relay.statistics.dropped == 3)
        _ = await relay.flush()
        #expect(sender.batches.first?.droppedEvents == 3)
        #expect(sender.all.map { $0.auditToken } == (4...8).map { FakeAuditToken.make(Int32($0)) }, "the oldest were dropped, the newest kept")
        relay.submit(exitEvent(9))
        _ = await relay.flush()
        #expect(sender.batches.last?.droppedEvents == 0, "a loss is reported once, after an accepted batch")
    }

    @Test("a failed batch is kept and retried and sequence gaps count as loss")
    func aFailedBatchIsKeptAndRetriedAndSequenceGapsCountAsLoss() async throws {
        let sender = RecordingSender()
        sender.setAccepting(false)
        let relay = ProcessLifecycleRelay(sender: sender, capacity: 50, batchSize: 10)
        relay.submit(exitEvent(1, sequence: 1))
        relay.submit(exitEvent(2, sequence: 2))
        relay.submit(exitEvent(3, sequence: 6))
        #expect(relay.statistics.dropped == 3, "sequence 3, 4 and 5 never arrived")
        let first = await relay.flush()
        #expect(!first)
        #expect(relay.statistics.buffered == 3)
        #expect(relay.statistics.failedBatches == 1)
        sender.setAccepting(true)
        let second = await relay.flush()
        #expect(second)
        #expect(sender.all.count == 3)
        #expect(sender.batches.first?.droppedEvents == 3)
        #expect(sender.all.compactMap(\.sequence) == [1, 2, 6], "order is kept across a retry")
    }

    /// Pins R-30: the relay looked into an empty buffer four times a second.
    @Test("without events the relay never wakes, and the next event goes out at once", .timeLimit(.minutes(1)))
    func aQuietRelayWaits() async {
        let clock = ManualClock()
        let sender = RecordingSender()
        let relay = ProcessLifecycleRelay(sender: sender, clock: clock)
        relay.start()
        defer { relay.stop() }
        await clock.waitForNextWake(in: 0.25)
        clock.advance(by: 0.25)
        await clock.waitForNextWake(in: nil)
        #expect(await clock.passQuietly(3_600) == 0)
        relay.submit(exitEvent(1))
        await clock.waitForNextWake(in: 0.25)
        #expect(sender.all.count == 1)
        // The rest of the burst follows together.
        for n in 2...4 { relay.submit(exitEvent(Int32(n))) }
        clock.advance(by: 0.25)
        while sender.all.count < 4, !Task.isCancelled { await Task.yield() }
        #expect(sender.batches.map(\.events.count) == [1, 3])
        // A service that is away is tried again every two seconds until it takes the event.
        await clock.waitForNextWake(in: 0.25)
        clock.advance(by: 0.25)
        await clock.waitForNextWake(in: nil)
        sender.setAccepting(false)
        relay.submit(exitEvent(5))
        await clock.waitForNextWake(in: 2)
        sender.setAccepting(true)
        clock.advance(by: 2)
        await clock.waitForNextWake(in: 0.25)
        #expect(sender.all.count == 5)
    }
}
