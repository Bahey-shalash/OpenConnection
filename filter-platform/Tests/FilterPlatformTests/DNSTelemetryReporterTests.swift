import DNSResolver
import Foundation
import PolicyWire
import PortsTestSupport
import Testing

@testable import DNSProxyCore

/// `DNSTelemetryReporter`: what a tick sends to the service and adopts from its answer, and the periodic loop on a `ManualClock`.
struct DNSTelemetryReporterTests {
    private final class FakeSink: DNSTelemetrySink, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var metrics: [DNSMetricsReport] = []
        private(set) var batches: [DNSLogBatch] = []
        var loggingActive = true
        var reachable = true
        var blockingRevision: String?
        /// Whether somebody looks, from a service that can call for a report; nil from an older one.
        var isWatched: Bool? {
            get { lock.withLock { _isWatched } }
            set { lock.withLock { _isWatched = newValue } }
        }
        private var _isWatched: Bool?
        /// How many metric reports have arrived; safe to read while the reporter's loop is running.
        var metricsCount: Int { lock.withLock { metrics.count } }
        func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck? {
            lock.withLock {
                metrics.append(report)
                return reachable ? DNSTelemetryAck(loggingActive: loggingActive, accepted: 0, blockingRevision: blockingRevision, isWatched: _isWatched) : nil
            }
        }
        func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck? {
            lock.withLock {
                batches.append(batch)
                return reachable ? DNSTelemetryAck(loggingActive: loggingActive, accepted: batch.entries.count) : nil
            }
        }
    }
    private func feed(_ c: DNSTelemetryCollector, count: Int) {
        for i in 0..<count {
            c.queryBegan()
            c.queryEnded(
                DNSQueryEvent(
                    time: testObservedAt, duration: 0.01, token: nil, name: "n\(i).example", queryType: "A", channel: .datagram, outcome: .answered,
                    route: DNSRouteInfo(reason: .base, unencrypted: false, primary: dot, secondary: nil), endpoint: dot))
        }
    }

    @Test("a tick tells the blocker that the service's policy changed")
    func aTickTellsTheBlockerOfAPolicyChange() async {
        let r = blockingRig()
        let sink = FakeSink()
        let reporter = DNSTelemetryReporter(collector: DNSTelemetryCollector(), sink: sink, blocker: r.gate)
        for revision in ["one", "one", "two"] {
            sink.blockingRevision = revision
            await reporter.tick()
            _ = await r.gate.verdict(name: "tracker.example", queryType: 1, token: Data(repeating: 7, count: 32))
        }
        #expect(r.checker.queries.count == 2, "asked at first and again after the change")
    }

    /// The service empties macOS's name cache on this, which helps only once the proxy no longer answers by the old rules.
    @Test("a tick confirms changed rules at once, and only after it took them over")
    func aTickConfirmsChangedRulesAtOnce() async {
        let r = blockingRig()
        let sink = FakeSink()
        let reporter = DNSTelemetryReporter(collector: DNSTelemetryCollector(), sink: sink, blocker: r.gate)
        for revision in ["one", "one", "two"] {
            sink.blockingRevision = revision
            await reporter.tick()
        }
        #expect(sink.metrics.map(\.followedBlockingRevision) == [nil, "one", "one", "one", "two"])
    }

    @Test("every report names the settings the proxy runs with")
    func everyReportNamesTheSettings() async {
        let sink = FakeSink()
        let reporter = DNSTelemetryReporter(collector: DNSTelemetryCollector(), sink: sink, settingsFingerprint: "f1")
        await reporter.tick()
        await reporter.tick()
        #expect(sink.metrics.map(\.settingsFingerprint) == ["f1", "f1"])
    }

    @Test("a tick sends the metrics and adopts the service's logging switch")
    func tickSendsMetricsAndAdoptsTheServicesLoggingSwitch() async {
        let c = DNSTelemetryCollector()
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink)
        sink.loggingActive = false
        feed(c, count: 3)
        var sent = await r.tick()
        #expect(sent == 0)
        #expect(sink.metrics.count == 1)
        #expect(sink.metrics[0].summaryMetrics.queryCount == 3)
        #expect(!c.loggingActive)
        #expect(sink.batches.isEmpty)
        sink.loggingActive = true
        sent = await r.tick()
        #expect(c.loggingActive, "the service said somebody is watching")
        feed(c, count: 5)
        sent = await r.tick()
        #expect(sent == 5)
        #expect(sink.batches.count == 1)
        #expect(sink.batches[0].entries.map(\.name) == (0..<5).map { "n\($0).example" })
        sink.loggingActive = false
        feed(c, count: 2)
        sent = await r.tick()
        #expect(sent == 0)
        #expect(!c.loggingActive)
        #expect(c.pendingCount == 0)
    }

    @Test("a large backlog is split and an unreachable service drops instead of replaying")
    func largeBacklogIsSplitAndAnUnreachableServiceDropsInsteadOfReplaying() async {
        let c = DNSTelemetryCollector()
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink)
        _ = await r.tick()
        c.setLoggingActive(true)
        feed(c, count: 400)
        let sent = await r.tick()
        #expect(sent == 400)
        #expect(sink.batches.map(\.entries.count) == [256, 144])
        sink.reachable = false
        feed(c, count: 10)
        let none = await r.tick()
        #expect(none == 0)
        #expect(c.loggingActive, "an unreachable service leaves the last switch as it was")
        #expect(c.pendingCount == 0, "the failed batch is dropped, not replayed later")
        sink.reachable = true
        let again = await r.tick()
        #expect(again == 0)
    }

    @Test("periodic reporting starts and stops")
    func periodicReportingStartsAndStops() async throws {
        let clock = ManualClock()
        let c = DNSTelemetryCollector(clock: clock)
        let sink = FakeSink()
        let r = DNSTelemetryReporter(collector: c, sink: sink, interval: 0.05, clock: clock)
        r.start()
        r.start()
        // One report at the start and one for each interval that passes; a second `start` adds no second loop.
        for round in 1...5 {
            await until("report \(round)") { sink.metricsCount == round }
            await clock.waitForSleepers(1)
            #expect(clock.sleeperCount == 1)
            clock.advance(by: 0.05)
        }
        await until("report 6") { sink.metricsCount == 6 }
        r.stop()
        await until("the loop ends") { clock.sleeperCount == 0 }
        clock.advance(by: 1)
        for _ in 0..<20 { await Task.yield() }
        #expect(sink.metricsCount == 6, "no report after stop")
    }

    /// Pins R-30: the statistics went to the service every two seconds, whether or not anybody looked.
    @Test("nobody looks: one report in five minutes, and one at once when the service calls")
    func anUnwatchedReporterRests() async {
        let clock = ManualClock()
        let sink = FakeSink()
        sink.loggingActive = false
        sink.isWatched = false
        let reporter = DNSTelemetryReporter(collector: DNSTelemetryCollector(clock: clock), sink: sink, clock: clock)
        reporter.start()
        await clock.waitForNextWake(in: 300)
        #expect(sink.metricsCount == 1)
        #expect(await clock.passQuietly(3_600) == 12)
        #expect(sink.metricsCount == 13)
        // Somebody opens the DNS page: the next reports follow every two seconds until the page is closed again.
        sink.isWatched = true
        reporter.reportNow()
        await clock.waitForNextWake(in: 2)
        #expect(sink.metricsCount == 14)
        sink.isWatched = false
        clock.advance(by: 2)
        await clock.waitForNextWake(in: 300)
        #expect(sink.metricsCount == 15)
        // A service that does not answer is tried again soon.
        sink.reachable = false
        reporter.reportNow()
        await clock.waitForNextWake(in: 2)
        #expect(sink.metricsCount == 16)
        reporter.stop()
        await until("the loop ends") { clock.sleeperCount == 0 }
    }
}
