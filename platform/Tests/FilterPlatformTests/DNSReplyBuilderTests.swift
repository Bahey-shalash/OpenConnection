import Foundation
import Testing

@testable import DNSProxyCore

/// The replies the proxy builds itself: what it refuses to echo, and the question bytes it copies.
struct DNSReplyBuilderTests {
    @Test("the blocked reply builder refuses what it cannot echo")
    func blockedReplyBuilderRefusesWhatItCannotEcho() {
        #expect(DNSReplyBuilder.blockedReply(to: Data(), type: 1) == nil)
        #expect(DNSReplyBuilder.blockedReply(to: Data(repeating: 0, count: 12), type: 1) == nil, "no question")
        var truncated = Array(DNS.query("tracker.example"))
        truncated.removeLast(6)
        #expect(DNSReplyBuilder.blockedReply(to: Data(truncated), type: 1) == nil)
        #expect(DNSReplyBuilder.blockedReply(to: DNS.query("tracker.example"), type: 1) != nil)
    }

    @Test("the question bytes reject pointers and truncation")
    func questionBytesRejectsPointersAndTruncation() {
        let query = DNS.query("Mixed.Case.Example")
        #expect(DNSReplyBuilder.questionBytes(in: query) == Data(query[12...]))
        var pointer = query
        pointer[12] = 0xC0
        #expect(DNSReplyBuilder.questionBytes(in: pointer) == nil)
        for cut in 12..<(query.count - 1) { #expect(DNSReplyBuilder.questionBytes(in: query.prefix(cut)) == nil, "cut at \(cut)") }
        #expect(DNSReplyBuilder.errorReply(to: Data([1, 2, 3]), code: .formatError) == nil)
    }
}
