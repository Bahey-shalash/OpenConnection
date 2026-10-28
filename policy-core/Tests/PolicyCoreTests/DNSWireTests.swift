import Foundation
import XCTest
@testable import PolicyCore

final class DNSWireTests: XCTestCase {
    func testCompressedCNAMEAndIPv6Packets() throws {
        let response = DNSFixture.response(
            "App.Example",
            answers: [
                .init(owner: "App.Example", ttl: 10, value: .cname("edge.example")),
                .init(owner: "edge.example", ttl: 30, value: .a([203, 0, 113, 10]))
            ])
        let parsed = try DNSWireParser.parse(response)
        XCTAssertTrue(parsed.isResponse)
        XCTAssertEqual(parsed.transactionID, 0x1234)
        XCTAssertEqual(parsed.questions[0].name.canonicalHostname, "app.example")
        XCTAssertEqual(parsed.answers[1].name.canonicalHostname, "edge.example")
        guard case .address(let v4) = parsed.answers[1].value else { return XCTFail("Expected A") }
        XCTAssertEqual(v4, "203.0.113.10")
        let ipv6 = try DNSWireParser.parse(
            DNSFixture.response(
                type: 28, answers: [.init(owner: "app.example", ttl: 40, value: .aaaa([0x20, 1, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]))]))
        guard case .address(let v6) = ipv6.answers[0].value else { return XCTFail("Expected AAAA") }
        XCTAssertEqual(v6, "2001:db8::1")
    }
    func testBoundsCompressionLoopsAndRecordLengths() throws {
        let query = DNSFixture.query()
        for prefix in 0..<query.count { XCTAssertThrowsError(try DNSWireParser.parse(query.prefix(prefix))) }
        var loop = Array(query)
        loop[12] = 0xc0
        loop[13] = 12
        XCTAssertThrowsError(try DNSWireParser.parse(Data(loop))) { XCTAssertEqual($0 as? DNSWireError, .compressionLoop) }
        var outside = Array(query)
        outside[12] = 0xff
        outside[13] = 0xff
        XCTAssertThrowsError(try DNSWireParser.parse(Data(outside)))
        var forward = Array(query)
        forward[12] = 0xc0
        forward[13] = 16
        XCTAssertThrowsError(try DNSWireParser.parse(Data(forward)))
        var reservedLabel = Array(query)
        reservedLabel[12] = 0x40
        XCTAssertThrowsError(try DNSWireParser.parse(Data(reservedLabel)))
        XCTAssertThrowsError(try DNSWireParser.parse(DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .a([1, 2, 3]))])))
        XCTAssertThrowsError(try DNSWireParser.parse(query + Data([0])))
        let tooLong =
            String(repeating: "a", count: 63) + "." + String(repeating: "b", count: 63) + "." + String(repeating: "c", count: 63) + "."
            + String(repeating: "d", count: 63)
        XCTAssertThrowsError(try DNSWireParser.parse(DNSFixture.query(tooLong)))
    }
    func testBinaryLabelsRemainDistinctAndUnknownDataIsRetained() throws {
        var query = Array(DNSFixture.query("a.example"))
        query[13] = 0xff
        let parsed = try DNSWireParser.parse(Data(query))
        XCTAssertNil(parsed.questions[0].name.canonicalHostname)
        XCTAssertEqual(parsed.questions[0].name.labels[0], Data([0xff]))
        let record = try DNSWireParser.parse(DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .opaque(type: 16, bytes: [2, 65, 66]))]))
        guard case .opaque(let raw) = record.answers[0].value else { return XCTFail("Expected opaque record") }
        XCTAssertEqual(raw, Data([2, 65, 66]))
        var nonIN = Array(DNSFixture.response(answers: [.init(owner: "app.example", ttl: 1, value: .a([1, 2, 3]))]))
        nonIN[DNSFixture.query().count + 5] = 3
        let nonINRecord = try DNSWireParser.parse(Data(nonIN)).answers[0]
        guard case .opaque(let nonINData) = nonINRecord.value else { return XCTFail("Non-IN A format is not assumed to be IPv4") }
        XCTAssertEqual(nonINData, Data([1, 2, 3]))
        let extendedCode = try DNSWireParser.parse(DNSFixture.response(additionals: [.init(owner: "", ttl: 0x01000000, value: .opaque(type: 41, bytes: []))]))
        XCTAssertEqual(extendedCode.responseCode, 16)
    }
}
