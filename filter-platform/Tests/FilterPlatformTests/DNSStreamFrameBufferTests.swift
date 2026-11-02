import Foundation
import Testing

@testable import DNSProxyCore

/// The two-byte length framing of DNS over a stream.
struct DNSStreamFrameBufferTests {
    @Test("the frame buffer handles split, coalesced and invalid framing")
    func streamFrameBufferHandlesSplitCoalescedAndInvalidFraming() throws {
        let first = DNS.query("a.example", id: 1)
        let second = DNS.query("b.example", id: 2)
        let stream = try #require(DNSStreamFrameBuffer.encode(first)) + #require(DNSStreamFrameBuffer.encode(second))
        var buffer = DNSStreamFrameBuffer()
        #expect(try buffer.append(stream.prefix(1)) == [])  // split length prefix
        #expect(try buffer.append(stream.dropFirst(1).prefix(5)) == [])
        let rest = try buffer.append(stream.dropFirst(6))
        #expect(rest == [first, second])
        #expect(buffer.bufferedByteCount == 0)
        var byByte = DNSStreamFrameBuffer()
        var collected: [Data] = []
        for byte in stream { collected += try byByte.append(Data([byte])) }
        #expect(collected == [first, second])
        var bad = DNSStreamFrameBuffer()
        #expect(throws: DNSStreamFrameBuffer.FrameError.invalidLength) { try bad.append(Data([0, 5, 1, 2, 3, 4, 5])) }
        var zero = DNSStreamFrameBuffer()
        #expect(throws: (any Error).self) { try zero.append(Data([0, 0])) }
        #expect(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 11)) == nil)
        #expect(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 65_536)) == nil)
        #expect(DNSStreamFrameBuffer.encode(Data(repeating: 0, count: 65_535)) != nil)
    }
}
