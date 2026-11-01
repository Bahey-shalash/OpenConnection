import Foundation
import Testing

@testable import DNSResolver

struct DNSFrameDecoderTests {
    @Test("a stream message arrives in fragments and a QUIC message ends with the FIN")
    func streamMessageArrivesInFragmentsAndQUICEndsWithTheFIN() throws {
        let message = queryPacket(response: true)
        let framed = try DNSFrameDecoder.encode(message)
        var decoder = DNSFrameDecoder()
        #expect(try decoder.append(framed.prefix(1), complete: false) == nil)
        #expect(try decoder.append(framed.dropFirst().dropLast(), complete: false) == nil)
        #expect(try decoder.append(framed.suffix(1), complete: false) == message)
        var quic = DNSFrameDecoder()
        #expect(try quic.append(framed, complete: false, requireFIN: true) == nil)
        #expect(try quic.append(Data(), complete: true, requireFIN: true) == message)
    }

    @Test("extra bytes, a short message, a cut-off message and an oversized message are refused")
    func malformedFramesAreRefused() throws {
        let framed = try DNSFrameDecoder.encode(queryPacket(response: true))
        var extra = DNSFrameDecoder()
        #expect(throws: (any Error).self) { try extra.append(framed + Data([0]), complete: true) }
        var short = DNSFrameDecoder()
        #expect(throws: (any Error).self) { try short.append(Data([0, 2, 0, 0]), complete: true) }
        var incomplete = DNSFrameDecoder()
        #expect(throws: (any Error).self) { try incomplete.append(framed.dropLast(), complete: true) }
        #expect(throws: (any Error).self) { try DNSFrameDecoder.encode(Data(repeating: 0, count: 65_536)) }
    }
}
