import Clocks
import Foundation
import Synchronization
import PolicyWire
import DNSResolver

// MARK: Reporting

/// The channel to the service. `nil` means the service could not be reached; nothing is retried or queued beyond the collector's own bounds.
public protocol DNSTelemetrySink: Sendable {
    func sendMetrics(_ report: DNSMetricsReport) async -> DNSTelemetryAck?
    func sendLogEntries(_ batch: DNSLogBatch) async -> DNSTelemetryAck?
}

/// Pushes the collector's snapshot and, while the service says someone wants them, the pending log records: every `interval` seconds while
/// somebody looks, else when the service calls for them (`reportNow`).
public final class DNSTelemetryReporter: Sendable {
    private let collector: DNSTelemetryCollector
    private let sink: any DNSTelemetrySink
    private let blocker: DNSBlockGate?
    /// What the proxy runs with, told to the service with every report.
    private let settingsFingerprint: String?
    private let interval: TimeInterval
    private let clock: any WallClock
    private let task = Mutex<Task<Void, Never>?>(nil)
    /// The pause between two reports.
    private let pause: WakeableSleep
    /// The longest pause while nobody looks. Should a call for a report ever be lost, the next one comes after it.
    static let longestPause: TimeInterval = 300

    init(
        collector: DNSTelemetryCollector, sink: any DNSTelemetrySink, blocker: DNSBlockGate? = nil, settingsFingerprint: String? = nil,
        interval: TimeInterval = 2, clock: any WallClock = SystemClock()
    ) {
        self.settingsFingerprint = settingsFingerprint
        self.blocker = blocker
        self.collector = collector
        self.sink = sink
        self.interval = interval
        self.clock = clock
        pause = WakeableSleep(clock: clock)
    }

    /// One round: metrics, whose ack switches logging on or off and tells the blocker of a policy change, then the log records that piled
    /// up. After a change the metrics go out once more at once, so that the service learns without delay that the new rules are in use.
    /// Returns the log records sent.
    @discardableResult
    func tick() async -> Int { await round().sent }

    /// One round, and whether somebody waits for the next one. A service that did not answer or cannot call gets it after `interval` too.
    private func round() async -> (sent: Int, isWatched: Bool) {
        var isWatched = true
        var report = collector.report()
        report.settingsFingerprint = settingsFingerprint
        for _ in 0..<2 {
            report.followedBlockingRevision = blocker?.followedRevision
            guard let ack = await sink.sendMetrics(report) else { break }
            collector.setLoggingActive(ack.loggingActive)
            isWatched = ack.isWatched ?? true
            guard blocker?.follow(revision: ack.blockingRevision) == true else { break }
        }
        var sent = 0
        while collector.loggingActive {
            let records = collector.takeLogRecords()
            if records.isEmpty { break }
            guard let ack = await sink.sendLogEntries(DNSLogBatch(entries: records)) else { break }  // the records are dropped, never replayed
            sent += ack.accepted
            collector.setLoggingActive(ack.loggingActive)
        }
        return (sent, isWatched)
    }
    /// The service may want a report, or runs again: sends one at once.
    func reportNow() { pause.wake() }
    public func start() {
        task.withLock { task in
            guard task == nil else { return }
            task = Task { [self] in
                while !Task.isCancelled {
                    let seconds = await round().isWatched ? interval : Self.longestPause
                    await pause.sleep(untilUptime: clock.uptime() + seconds, tolerance: seconds / 10)
                }
            }
        }
    }
    public func stop() {
        let running = task.withLock { task -> Task<Void, Never>? in
            defer { task = nil }
            return task
        }
        running?.cancel()
    }
}

extension DNSResolverTransport {
    /// The resolver package's protocol, as the wire names it (the same five words).
    public init(_ kind: ResolverProtocol) { self.init(rawValue: kind.rawValue) }
}
