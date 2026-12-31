import PortsTestSupport
import PolicyCore
import PolicyService
import AgentClient
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

// MARK: fakes for the DNS dashboard model

/// A DNS source that answers from what a test sets and records how it is called.
final class FakeDNS: DNSSource, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [DNSLogEntry] = []
    private var lost = 0
    private var handler: (@Sendable (DNSPush) -> Void)?
    var subscribeCount = 0, unsubscribeCount = 0
    var filters: [DNSLogFilter] = []
    var subscriptions: [DNSSubscription] = []
    var failure: (any Error)?
    /// Runs while the page waits for its first answer.
    var whileSubscribing: (@Sendable () async -> Void)?
    /// Runs while the service is told that nobody looks any more.
    var whileUnsubscribing: (@Sendable () async -> Void)?
    var snapshot: DNSMetricsSnapshot
    init() throws { snapshot = try Self.snapshot(queries: 10) }

    static func entry(
        _ n: UInt64, outcome: String = "answered", name: String? = nil, process: String? = "/usr/bin/curl", user: UInt32 = 501, second: UInt64? = nil
    ) throws -> DNSLogEntry {
        var json: [String: Any] = [
            "sequence": n, "time": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + Double(second ?? n))),
            "name": name ?? "host\(n).example.com", "queryType": "A", "outcome": outcome,
            "resolverRole": "primary", "resolver": "dns.example.org", "dnsProtocol": "https", "channel": "udp", "route": "base", "usedSecondary": false,
            "userID": user
        ]
        if let process { json["process"] = process }
        return try FakeBackend.decode(json)
    }
    static func snapshot(queries: Int, blocked: Int = 0, stale: Bool = false) throws -> DNSMetricsSnapshot {
        let now = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000))
        func resolver(_ proto: String, done: Int, ok: Int, avg: Double) -> [String: Any] {
            [
                "creationDate": now, "dnsProtocol": proto, "serverName": "dns.example.org", "completionCount": done, "successCount": ok,
                "failureCount": done - ok, "secondaryUsageCount": 0, "consecutiveOutcomeCount": 0, "averageResponseTime": avg, "maximumResponseTime": avg * 3,
                "runningCount": 0, "abortionCount": 0
            ]
        }
        var secondary = resolver("tls", done: 4, ok: 3, avg: 0.05)
        secondary["secondaryUsageCount"] = 4
        let summary: [String: Any] = [
            "creationDate": now, "windowSeconds": 120, "queryCount": queries, "answeredCount": queries - 1, "failureCount": 1, "formatErrorCount": 0,
            "refusedCount": 0, "notImplementedCount": 0, "droppedCount": 0, "truncatedCount": 0, "abortionCount": 0, "runningCount": 0,
            "averageResponseTime": 0.02, "blockedCount": blocked, "exceptionRouteCount": 2, "profileRouteCount": 0, "baseRouteCount": queries - 2,
            "queriesByProtocol": ["https": queries - 4, "tls": 4]
        ]
        return try FakeBackend.decode([
            "report": [
                "summaryMetrics": summary, "primaryResolverMetrics": resolver("https", done: 6, ok: 6, avg: 0.02), "secondaryResolverMetrics": secondary
            ], "receivedAt": now, "stale": stale, "loggingActive": true
        ])
    }
    static func push(_ seq: UInt64, entries: [DNSLogEntry], previous: UInt64, metrics: DNSMetricsSnapshot? = nil) throws -> DNSPush {
        var json: [String: Any] = [
            "sequence": seq, "entries": try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(entries)), "previousLogSequence": previous,
            "lastLogSequence": entries.last?.sequence ?? previous
        ]
        if let metrics { json["metrics"] = try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(metrics)) }
        return try FakeBackend.decode(json)
    }
    func set(_ e: [DNSLogEntry]) { lock.withLock { entries = e } }
    /// The next reads say that this many entries were gone before them.
    func lose(_ count: Int) { lock.withLock { lost = count } }
    func deliver(_ push: DNSPush) { lock.withLock { handler }?(push) }
    var hasHandler: Bool { lock.withLock { handler != nil } }

    func metrics() async throws -> DNSMetricsSnapshot { snapshot }
    func log(filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult {
        let (list, f, gone): ([DNSLogEntry], (any Error)?, Int) = lock.withLock {
            filters.append(filter)
            return (entries, failure, lost)
        }
        if let f { throw f }
        let picked = Array(list.filter { $0.sequence > (filter.afterSequence ?? 0) }.suffix(limit))
        return try FakeBackend.decode([
            "entries": try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(picked)), "lastSequence": list.last?.sequence ?? 0, "missed": gone,
            "loggingActive": true, "capacity": 2000
        ])
    }
    func subscribe(_ s: DNSSubscription) async throws -> DNSSubscriptionReply {
        try Task.checkCancellation()  // as the connection to the service does
        await whileSubscribing?()
        let (last, f): (UInt64, (any Error)?) = lock.withLock {
            subscribeCount += 1
            subscriptions.append(s)
            return (entries.last?.sequence ?? 0, failure)
        }
        if let f { throw f }
        return try FakeBackend.decode([
            "metrics": try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(snapshot)), "lastLogSequence": last, "capacity": 2000
        ])
    }
    func unsubscribe() async throws {
        await whileUnsubscribing?()
        lock.withLock { unsubscribeCount += 1 }
    }
    func setUpdateHandler(_ h: (@Sendable (DNSPush) -> Void)?) { lock.withLock { handler = h } }
}
