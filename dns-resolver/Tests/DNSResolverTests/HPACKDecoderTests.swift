import Testing

@testable import DNSResolver

/// HPACK is checked against the worked examples of RFC 7541 appendix C, so the decoder never validates its own encoder.
struct HPACKDecoderTests {
    private func headers(_ list: [HPACKHeader]) -> [String] { list.map { "\($0.name): \($0.value)" } }

    @Test("integers are coded as in RFC 7541 appendix C.1 and a bad one is refused")
    func integersAreCodedAsInAppendixC1() throws {
        var index = 0
        let ten = try HPACKDecoder.integer([0b01010], &index, prefix: 5)
        #expect(ten == 10)
        index = 0
        let thirteenThirtySeven = try HPACKDecoder.integer([0b00011111, 0b10011010, 0b00001010], &index, prefix: 5)
        #expect(thirteenThirtySeven == 1337)
        index = 0
        let fortyTwo = try HPACKDecoder.integer([0b00101010], &index, prefix: 8)
        #expect(fortyTwo == 42)
        #expect(HPACKEncoder.integer(1337, prefix: 5, flags: 0) == [0x1f, 0x9a, 0x0a])
        #expect(HPACKEncoder.integer(10, prefix: 5, flags: 0) == [0x0a])
        index = 0
        #expect(throws: HPACKError.integerOverflow, "oversized integer") {
            try HPACKDecoder.integer([0x1f, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01], &index, prefix: 5)
        }
        index = 0
        #expect(throws: HPACKError.truncated) { try HPACKDecoder.integer([0x1f, 0x9a], &index, prefix: 5) }
    }

    @Test("request examples with Huffman coding keep the dynamic table across blocks")
    func requestExamplesKeepTheDynamicTableAcrossBlocks() throws {
        var decoder = HPACKDecoder()
        #expect(
            headers(try decoder.decode(hexBytes("828684418cf1e3c2e5f23a6ba0ab90f4ff")))
                == [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com"])
        #expect(decoder.dynamicTableSize == 57)
        #expect(
            headers(try decoder.decode(hexBytes("828684be5886a8eb10649cbf")))
                == [":method: GET", ":scheme: http", ":path: /", ":authority: www.example.com", "cache-control: no-cache"])
        #expect(decoder.dynamicTableSize == 110)
        #expect(
            headers(try decoder.decode(hexBytes("828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf")))
                == [":method: GET", ":scheme: https", ":path: /index.html", ":authority: www.example.com", "custom-key: custom-value"])
        #expect(decoder.dynamicTableSize == 164)
        #expect(decoder.dynamicEntryCount == 3)
    }

    @Test("response examples with Huffman coding evict from a small table")
    func responseExamplesEvictFromASmallTable() throws {
        var decoder = HPACKDecoder(maximumTableSize: 256)
        // Appendix C.5/C.6 assume SETTINGS_HEADER_TABLE_SIZE = 256, which is this decoder's configured maximum.
        #expect(
            headers(
                try decoder.decode(
                    hexBytes("488264025885aec3771a4b6196d07abe941054d444a8200595040b8166e082a62d1bff6e919d29ad171863c78f0b97c8e9ae82ae43d3")))
                == [":status: 302", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:21 GMT", "location: https://www.example.com"])
        #expect(decoder.dynamicTableSize == 222)
        #expect(
            headers(try decoder.decode(hexBytes("4883640effc1c0bf")))
                == [":status: 307", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:21 GMT", "location: https://www.example.com"])
        #expect(
            headers(
                try decoder.decode(
                    hexBytes(
                        "88c16196d07abe941054d444a8200595040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2e6c7b335dfdfcd5b3960d5af27087f3672c1ab270f"
                            + "b5291f9587316065c003ed4ee5b1063d5007"
                    )))
                == [
                    ":status: 200", "cache-control: private", "date: Mon, 21 Oct 2013 20:13:22 GMT", "location: https://www.example.com",
                    "content-encoding: gzip", "set-cookie: foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"
                ])
        #expect(decoder.dynamicTableSize == 215)
    }

    @Test("literals without indexing leave the table empty and the table-size rules are enforced")
    func literalsWithoutIndexingAndTableSizeRules() throws {
        var decoder = HPACKDecoder()
        // C.2.2 literal without indexing and C.2.3 never indexed leave the table empty.
        let withoutIndexing = try decoder.decode(hexBytes("040c2f73616d706c652f70617468"))
        #expect(headers(withoutIndexing) == [":path: /sample/path"])
        let neverIndexed = try decoder.decode(hexBytes("100870617373776f726406736563726574"))
        #expect(headers(neverIndexed) == ["password: secret"])
        #expect(decoder.dynamicEntryCount == 0)
        #expect(throws: HPACKError.invalidTableSizeUpdate, "size update after a field") { try decoder.decode([0x82, 0x3f, 0xe1, 0x1f]) }
        var small = HPACKDecoder(maximumTableSize: 100)
        #expect(throws: HPACKError.invalidTableSizeUpdate, "update above our advertised maximum") { try small.decode(hexBytes("3fe101")) }
        #expect(throws: HPACKError.invalidIndex, "index zero") { try decoder.decode([0x80]) }
        #expect(throws: HPACKError.invalidIndex, "index beyond both tables") { try decoder.decode([0xff, 0x40]) }
        #expect(throws: HPACKError.invalidHeaderName, "uppercase name") { try decoder.decode(HPACKEncoder.literal(name: "Upper", value: "x")) }
        #expect(throws: HPACKError.truncated, "truncated literal") {
            try decoder.decode(HPACKEncoder.literal(name: "a", value: "x") + [0x82, 0x0f])
        }
    }

    @Test("a header list over the maximum size is refused")
    func headerListSizeIsBounded() {
        var decoder = HPACKDecoder(maximumHeaderListSize: 200)
        let block = (0..<10).flatMap { HPACKEncoder.literal(name: "x-\($0)", value: String(repeating: "v", count: 30)) }
        #expect(throws: HPACKError.headerListTooLarge) { try decoder.decode(block) }
    }
}

extension HPACKDecoderTests {
    /// The server counts the bytes it sent. A byte that is not UTF-8 takes three as text, and a table counted by the text drops entries early.
    @Test("the table is counted in the bytes sent, whatever they decode to")
    func tableCountsTheBytesSent() throws {
        func entry(_ value: [UInt8]) -> [UInt8] { [0x40, 1, UInt8(ascii: "x"), UInt8(value.count)] + value }
        var decoder = HPACKDecoder()
        let latin = [UInt8](repeating: UInt8(ascii: "a"), count: 16) + [0xe9]
        // A table of 100 bytes holds exactly these two entries of 1 + 17 + 32.
        _ = try decoder.decode([0x3f, 0x45] + entry(latin) + entry([UInt8](repeating: UInt8(ascii: "b"), count: 17)))
        #expect(decoder.dynamicEntryCount == 2)
        #expect(decoder.dynamicTableSize == 100)
        #expect(try decoder.decode([0x80 | 63]).first?.value.hasPrefix("aaaa") == true)
    }
}
