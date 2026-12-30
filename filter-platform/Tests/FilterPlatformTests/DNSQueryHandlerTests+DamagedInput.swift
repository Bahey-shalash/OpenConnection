import Foundation
import PolicyWire
import SharedTestSupport
import Testing

@testable import DNSProxyCore

/// Programs send the queries and servers the answers. However damaged both are, the proxy goes on.
extension DNSQueryHandlerTests {
    private static let queries = [DNS.query("www.example.com"), DNS.query("www.example.com", type: 28, edns: 4096)]
    private static let replies = [
        DNS.response(to: queries[0], answers: [DNS.cname("www.example.com", "cdn.example.net"), DNS.a("cdn.example.net", 1)]),
        DNS.response(to: queries[1], answers: [], rcode: 3)
    ]

    @Test("damaged queries and answers never crash the proxy, and every reply carries the id of its query")
    func damagedQueriesAndAnswers() async {
        let log = EventLog()
        for round in 0..<DamagedInput.count(3_000) {
            var input = DamagedInput(seed: UInt64(round))
            let query = round % 2 == 0 ? Self.queries[round / 2 % 2] : input.make(from: Self.queries, garbage: round % 16 == 1)
            let answer = input.make(from: Self.replies, garbage: round % 16 == 0)
            let handler = DNSQueryHandler(upstream: ScriptedUpstream { _ in answer }, telemetry: log)
            let reply = await handler.handle(query, channel: round % 3 == 0 ? .stream : .datagram, appAuditToken: nil)
            if let reply { #expect(reply.prefix(2) == query.prefix(2), "round \(round)") }
        }
        #expect(log.events.contains { $0.outcome == .answered })
    }

    @Test("a damaged stream of messages never crashes the framing")
    func damagedStream() {
        let stream = Data(Self.queries.compactMap(DNSStreamFrameBuffer.encode).joined())
        var framed = 0
        DamagedInput.forEach([stream], rounds: 2_000) { data, input in
            var buffer = DNSStreamFrameBuffer()
            for piece in input.pieces(of: data) {
                guard let messages = try? buffer.append(piece) else { return }
                framed += messages.count
            }
        }
        #expect(framed > 100)
    }
}
