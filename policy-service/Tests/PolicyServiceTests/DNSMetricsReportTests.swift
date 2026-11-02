import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// The DNS metrics report and the log outcomes on the wire.
struct DNSMetricsReportTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("the metrics report and the log outcomes round-trip on the wire")
    func wireTypesRoundTrip() throws {
        let report = DNSMetricsReport(
            summaryMetrics: DNSSummaryMetrics(creationDate: t0, queryCount: 5, queriesByProtocol: ["tls": 4, "udp": 1]),
            primaryResolverMetrics: DNSResolverMetrics(
                creationDate: t0, endpoint: "9.9.9.9:853", dnsProtocol: .tls, completionCount: 4, successCount: 4, averageResponseTime: 0.03),
            secondaryResolverMetrics: nil, exceptionResolverMetrics: DNSResolverMetrics(creationDate: t0, dnsProtocol: .udp))
        let data = try WireCoding.encoder.encode(report)
        #expect(try WireCoding.decoder.decode(DNSMetricsReport.self, from: data) == report)
        let text = String(decoding: data, as: UTF8.self)
        for key in [
            "summaryMetrics", "primaryResolverMetrics", "exceptionResolverMetrics", "completionCount", "successCount", "averageResponseTime", "dnsProtocol"
        ] { #expect(text.contains(key), "\(key)") }
        #expect(!(text.contains("secondaryResolverMetrics")), "absent cards are omitted")
        for outcome in DNSLogOutcome.allCases { #expect(try JSONDecoder().decode(DNSLogOutcome.self, from: JSONEncoder().encode(outcome)) == outcome) }
        #expect(DNSLogOutcome.allCases.filter(\.isError).count == (DNSLogOutcome.allCases.count - 3), "answered, truncated and blocked are not errors")
    }
}
