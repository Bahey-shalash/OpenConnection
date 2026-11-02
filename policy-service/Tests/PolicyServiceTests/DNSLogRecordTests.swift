import Clocks
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The log record and the summary metrics decode what an older or a newer writer sent.
struct DNSLogRecordTests {
    @Test("the blocked outcome and the new fields decode tolerantly both ways")
    func blockedOutcomeAndNewFieldsDecodeTolerantlyBothWays() throws {
        // A log record from an older proxy has neither field.
        let old =
            #"{"time":"2026-10-28T10:00:00Z","name":"a.example","queryType":"A","outcome":"answered","resolverRole":"primary","channel":"udp","#
            + #""route":"base","usedSecondary":false}"#
        let record = try WireCoding.decoder.decode(DNSLogRecord.self, from: Data(old.utf8))
        #expect(record.ruleID == nil)
        #expect(record.groupID == nil)
        // An unknown outcome from a newer writer does not fail the batch.
        let future = old.replacingOccurrences(of: "\"answered\"", with: "\"someFutureOutcome\"")
        #expect(try WireCoding.decoder.decode(DNSLogRecord.self, from: Data(future.utf8)).outcome == .dropped)
        // The new case round-trips and is not an error.
        let blocked = DNSLogRecord(time: Date(timeIntervalSince1970: 5), name: "a.example", queryType: "A", outcome: .blocked, ruleID: "r1", groupID: "g1")
        let back = try WireCoding.decoder.decode(DNSLogRecord.self, from: try WireCoding.encoder.encode(blocked))
        #expect(back == blocked)
        #expect(!DNSLogOutcome.blocked.isError)
        // Summary metrics from an older proxy carry no blocked count.
        let summary = DNSSummaryMetrics(creationDate: Date(timeIntervalSince1970: 1), queryCount: 3)
        var json = try #require(JSONSerialization.jsonObject(with: WireCoding.encoder.encode(summary)) as? [String: Any])
        #expect(json["blockedCount"] == nil, "nil is omitted from the encoding")
        json.removeValue(forKey: "blockedCount")
        #expect(try WireCoding.decoder.decode(DNSSummaryMetrics.self, from: JSONSerialization.data(withJSONObject: json)).blockedCount == nil)
        let counted = DNSSummaryMetrics(creationDate: Date(timeIntervalSince1970: 1), queryCount: 3, blockedCount: 2)
        #expect(try WireCoding.decoder.decode(DNSSummaryMetrics.self, from: WireCoding.encoder.encode(counted)).blockedCount == 2)
    }
}
