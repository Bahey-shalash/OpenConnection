import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import DNSProxyCore

/// The bytes of the proxy's own answer for a blocked name, with a 0x20-cased question (N01).
struct DNSReplyBuilderGoldenTests {
    private func reply(type: UInt16) throws -> Data {
        let query = DNS.query("TrAcKeR.ExAmPlE", type: type, id: 0xBEEF)
        return try #require(DNSReplyBuilder.blockedReply(to: query, type: type))
    }

    /// Pins invariants.md N01: the blocked A and AAAA replies are byte-exact and echo the cased question.
    @Test(
        "the blocked A and AAAA replies match the committed bytes and echo the cased question",
        arguments: [("blocked-a.hex", UInt16(1)), ("blocked-aaaa.hex", 28)])
    func blockedRepliesMatchTheCommittedBytes(name: String, type: UInt16) throws {
        let built = try reply(type: type)
        let hex = Data(built.map { String(format: "%02x", $0) }.joined().appending("\n").utf8)
        let golden = try GoldenFile.data("DNSBlockedReply", name, record: { hex })
        #expect(String(decoding: golden, as: UTF8.self) == String(decoding: hex, as: UTF8.self), "\(name)")
        let decoded = try DNSWireParser.parse(Data(Self.bytes(fromHex: String(decoding: golden, as: UTF8.self))))
        #expect(decoded.responseCode == 0)
        #expect(decoded.answers.count == 1)
        #expect(decoded.answers[0].ttl == 60)
        #expect(DNSReplyBuilder.questionBytes(in: built) == DNSReplyBuilder.questionBytes(in: DNS.query("TrAcKeR.ExAmPlE", type: type)))
    }

    private static func bytes(fromHex text: String) -> [UInt8] {
        let digits = Array(text.filter { $0.isHexDigit })
        return stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
    }
}
