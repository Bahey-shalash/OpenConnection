import XCTest
import Foundation
import PolicyCore
import PolicyService
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform
import PolicyWire

/// The bytes of the proxy's own answer for a blocked name, with a 0x20-cased question (N01).
final class DNSBlockedReplyGoldenTests: XCTestCase {
    private func reply(type: UInt16) throws -> Data {
        let query = DNS.query("TrAcKeR.ExAmPlE", type: type, id: 0xBEEF)
        return try XCTUnwrap(DNSReplyBuilder.blockedReply(to: query, type: type))
    }

    /// Pins invariants.md N01: the blocked A and AAAA replies are byte-exact and echo the cased question.
    func testBlockedRepliesMatchTheCommittedBytes() throws {
        for (name, type) in [("blocked-a.hex", UInt16(1)), ("blocked-aaaa.hex", 28)] {
            let built = try reply(type: type)
            let hex = Data(built.map { String(format: "%02x", $0) }.joined().appending("\n").utf8)
            let golden = try GoldenFile.data("DNSBlockedReply", name, record: hex)
            XCTAssertEqual(String(decoding: golden, as: UTF8.self), String(decoding: hex, as: UTF8.self), name)
            let decoded = try DNSWireParser.parse(Data(Self.bytes(fromHex: String(decoding: golden, as: UTF8.self))))
            XCTAssertEqual(decoded.responseCode, 0)
            XCTAssertEqual(decoded.answers.count, 1)
            XCTAssertEqual(decoded.answers[0].ttl, 60)
            XCTAssertEqual(DNSReplyBuilder.questionBytes(in: built), DNSReplyBuilder.questionBytes(in: DNS.query("TrAcKeR.ExAmPlE", type: type)))
        }
    }

    private static func bytes(fromHex text: String) -> [UInt8] {
        let digits = Array(text.filter { $0.isHexDigit })
        return stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
    }
}
