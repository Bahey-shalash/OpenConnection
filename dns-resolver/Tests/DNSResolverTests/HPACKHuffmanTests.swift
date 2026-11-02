import Testing

@testable import DNSResolver

struct HPACKHuffmanTests {
    @Test("every byte round-trips and the RFC example encodes to its published bytes")
    func everyByteRoundTripsAndTheRFCExampleMatches() throws {
        let all = Array(0...255).map(UInt8.init)
        #expect(try HPACKHuffman.decode(HPACKHuffman.encode(all)[...], maximumLength: 1000) == all)
        #expect(try HPACKHuffman.decode(HPACKHuffman.encode(Array("www.example.com".utf8))[...], maximumLength: 100) == Array("www.example.com".utf8))
        #expect(HPACKHuffman.encode(Array("www.example.com".utf8)) == hexBytes("f1e3c2e5f23a6ba0ab90f4ff"))
    }

    // Padding that is not all ones, longer than 7 bits, or a whole EOS symbol is a decoding error.
    @Test("padding that is not ones, a long padding and an oversized result are refused")
    func badPaddingAndOversizedResultsAreRefused() {
        #expect(throws: HPACKError.invalidHuffman, "zero bits in padding") { try HPACKHuffman.decode([0x1f, 0xfe][...], maximumLength: 10) }
        #expect(throws: HPACKError.invalidHuffman, "EOS / long padding") {
            try HPACKHuffman.decode([0xff, 0xff, 0xff, 0xff][...], maximumLength: 10)
        }
        #expect(throws: HPACKError.headerListTooLarge) {
            try HPACKHuffman.decode(HPACKHuffman.encode(Array(repeating: 0x61, count: 50))[...], maximumLength: 10)
        }
    }
}
