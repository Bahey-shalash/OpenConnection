import Foundation
import PolicyWire
import DNSResolver

/// Builds the DNS dashboard snapshot (summary and three resolver cards) from the queries in the window (SRP-PLAT-06). Pure: the
/// collector copies its state under its lock and the aggregation runs on that copy, so recording a query never waits for it.
struct DNSMetricsAggregator {
    /// The queries that ended inside the window, oldest first.
    let records: [DNSTelemetryRecord]
    let lifetime: [DNSResolverRole: DNSResolverLifetime]
    /// The resolvers the settings name, shown on their cards before the first query.
    let configured: (primary: ResolverEndpoint?, secondary: ResolverEndpoint?)
    /// Queries begun and not yet ended.
    let running: Int
    let created: Date
    let windowSeconds: Int

    func report() -> DNSMetricsReport {
        DNSMetricsReport(
            summaryMetrics: summary(), primaryResolverMetrics: card(.primary), secondaryResolverMetrics: card(.secondary),
            exceptionResolverMetrics: card(.exception))
    }

    /// Counts by outcome and route, the protocols of answered queries, their mean time and the last completion.
    func summary() -> DNSSummaryMetrics {
        var summary = DNSSummaryMetrics(creationDate: created, windowSeconds: windowSeconds)
        summary.blockedCount = 0
        summary.queryCount = records.count
        summary.runningCount = running
        var latencies: [Double] = []
        for item in records {
            let event = item.event
            switch event.outcome {
            case .answered: summary.answeredCount += 1
            case .truncated:
                summary.answeredCount += 1
                summary.truncatedCount += 1
            case .timeout, .serverFailure, .noResolver: summary.failureCount += 1
            case .formatError: summary.formatErrorCount += 1
            case .refused: summary.refusedCount += 1
            case .notImplemented: summary.notImplementedCount += 1
            case .dropped: summary.droppedCount += 1
            case .cancelled: summary.abortionCount += 1
            case .blocked: summary.blockedCount = (summary.blockedCount ?? 0) + 1
            }
            switch event.route?.reason {
            case .exception?: summary.exceptionRouteCount += 1
            case .profile?: summary.profileRouteCount += 1
            case .base?: summary.baseRouteCount += 1
            case nil: break
            }
            if event.outcome == .answered || event.outcome == .truncated {
                latencies.append(event.duration)
                if let kind = event.endpoint?.kind.rawValue { summary.queriesByProtocol[kind, default: 0] += 1 }
            }
            if event.outcome != .cancelled { summary.lastCompletionDate = max(summary.lastCompletionDate ?? .distantPast, item.end) }
        }
        summary.averageResponseTime = latencies.isEmpty ? nil : latencies.reduce(0, +) / Double(latencies.count)
        return summary
    }

    /// One resolver's card, or nil when the resolver is neither configured nor seen.
    func card(_ role: DNSResolverRole) -> DNSResolverMetrics? {
        let own = records.filter { $0.role == role }
        let life = lifetime[role]
        let endpoint = life?.endpoint ?? (role == .primary ? configured.primary : role == .secondary ? configured.secondary : nil)
        guard !own.isEmpty || endpoint != nil || life?.lastCompletion != nil else { return nil }
        var metrics = DNSResolverMetrics(
            creationDate: created, endpoint: endpoint.map(DNSDescribe.endpoint), dnsProtocol: endpoint.map { DNSResolverTransport($0.kind) },
            serverName: endpoint?.serverName)
        var times: [Double] = []
        for item in own {
            switch item.event.outcome {
            case .cancelled: metrics.abortionCount += 1
            case let outcome where DNSTelemetryCollector.isFailure(outcome):
                metrics.completionCount += 1
                metrics.failureCount += 1
            default:
                metrics.completionCount += 1
                metrics.successCount += 1
                times.append(item.event.duration)
            }
            if item.event.usedSecondary { metrics.secondaryUsageCount += 1 }
        }
        // The secondary card is the failover path itself; the primary card reports how often the primary was passed over.
        if role == .primary {
            metrics.secondaryUsageCount = records.filter { $0.role == .secondary }.count
        }
        metrics.averageResponseTime = times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
        metrics.maximumResponseTime = times.max()
        metrics.lastCompletionDate = life?.lastCompletion
        metrics.lastError = life?.lastError
        metrics.lastErrorDate = life?.lastErrorDate
        metrics.consecutiveOutcomeCount = life?.streak ?? 0
        metrics.lastOutcomeSucceeded = life?.lastSucceeded
        if let endpoint {
            metrics.transportMetrics = DNSTransportMetrics(
                httpVersion: endpoint.kind == .https ? "HTTP/2" : nil, remoteEndpoint: DNSDescribe.endpoint(endpoint))
        }
        return metrics
    }
}
