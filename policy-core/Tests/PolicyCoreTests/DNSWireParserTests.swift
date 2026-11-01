import Foundation
import Testing
@testable import PolicyCore

struct DNSWireParserTests {
    @Test("compressed CNAME and IPv6 packets are parsed")
    func compressedCNAMEAndIPv6PacketsAreParsed() throws {
        let response = DNSFixture.response(
            "App.Example",
            answers: [
                .init(owner: "App.Example", ttl: 10, value: .cname("edge.example")),
                .init(owner: "edge.example", ttl: 30, value: .a([203, 0, 113, 10]))
            ])
        let parsed = try DNSWireParser.parse(response)
        #expect(parsed.isResponse)
        #expect(parsed.transactionID == 0x1234)
        #expect(parsed.questions[0].name.canonicalHostname == "app.example")
        #expect(parsed.answers[1].name.canonicalHostname == "edge.example")
        guard case .address(let v4) = parsed.answers[1].value else {
            Issue.record("Expected A")
            return
        }
        #expect(v4 == "203.0.113.10")
        let ipv6 = try DNSWireParser.parse(
            DNSFixture.response(
                type: 28, answers: [.init(owner: "app.example", ttl: 40, value: .aaaa([0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]))]))
        guard case .address(let v6) = ipv6.answers[0].value else {
            Issue.record("Expected AAAA")
            return
        }
        #expect(v6 == "2001:db8::1")
    }
    /// The query with two bytes of its first name replaced.
    private static func query(setting first: UInt8, _ second: UInt8) -> Data {
        var bytes = Array(DNSFixture.query())
        bytes[12] = first
        bytes[13] = second
        return Data(bytes)
    }

    /// A packet the parser must refuse, with the sentence that says why.
    struct MalformedPacket: Sendable, CustomTestStringConvertible {
        let label: String
        let packet: Data
        var testDescription: String { label }
    }

    @Test("a query cut short at any length is refused", arguments: Array(0..<DNSFixture.query().count))
    func queryCutShortAtAnyLengthIsRefused(length: Int) {
        #expect(throws: (any Error).self) { try DNSWireParser.parse(DNSFixture.query().prefix(length)) }
    }

    @Test("a name that points at itself is a compression loop")
    func nameThatPointsAtItselfIsACompressionLoop() {
        #expect(throws: DNSWireError.compressionLoop) { try DNSWireParser.parse(Self.query(setting: 0xc0, 12)) }
    }

    @Test(
        "a malformed packet is refused",
        arguments: [
            MalformedPacket(label: "a pointer outside the packet", packet: DNSWireParserTests.query(setting: 0xff, 0xff)),
            MalformedPacket(label: "a pointer forward into the question", packet: DNSWireParserTests.query(setting: 0xc0, 16)),
            MalformedPacket(label: "a reserved label type", packet: DNSWireParserTests.query(setting: 0x40, DNSFixture.query()[13])),
            MalformedPacket(
                label: "an A record of three bytes",
                packet: DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .a([1, 2, 3]))])),
            MalformedPacket(label: "a byte after the last record", packet: DNSFixture.query() + Data([0])),
            MalformedPacket(
                label: "a name of more than 255 bytes",
                packet: DNSFixture.query(
                    String(repeating: "a", count: 63) + "." + String(repeating: "b", count: 63) + "." + String(repeating: "c", count: 63) + "."
                        + String(repeating: "d", count: 63)))
        ])
    func malformedPacketIsRefused(test: MalformedPacket) {
        #expect(throws: (any Error).self) { try DNSWireParser.parse(test.packet) }
    }

    @Test("binary labels stay distinct and unknown record data is retained")
    func binaryLabelsStayDistinctAndUnknownRecordDataIsRetained() throws {
        var query = Array(DNSFixture.query("a.example"))
        query[13] = 0xff
        let parsed = try DNSWireParser.parse(Data(query))
        #expect(parsed.questions[0].name.canonicalHostname == nil)
        #expect(parsed.questions[0].name.labels[0] == Data([0xff]))
        let record = try DNSWireParser.parse(DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .opaque(type: 16, bytes: [2, 65, 66]))]))
        guard case .opaque(let raw) = record.answers[0].value else {
            Issue.record("Expected opaque record")
            return
        }
        #expect(raw == Data([2, 65, 66]))
        var nonIN = Array(DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .a([1, 2, 3]))]))
        nonIN[DNSFixture.query().count + 5] = 3
        let nonINRecord = try DNSWireParser.parse(Data(nonIN)).answers[0]
        guard case .opaque(let nonINData) = nonINRecord.value else {
            Issue.record("Non-IN A format is not assumed to be IPv4")
            return
        }
        #expect(nonINData == Data([1, 2, 3]))
        let extendedCode = try DNSWireParser.parse(DNSFixture.response(additionals: [.init(owner: "", ttl: 0x01000000, value: .opaque(type: 41, bytes: []))]))
        #expect(extendedCode.responseCode == 16)
    }
}
