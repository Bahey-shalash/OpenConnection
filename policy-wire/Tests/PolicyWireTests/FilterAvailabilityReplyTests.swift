import Foundation
import PolicyWire
import Testing

/// The filter's availability answer decodes tolerantly: a protection or a damaged-state answer that this version does not know is no answer
/// (nil), and the rest of the answer still counts (F-02).
struct FilterAvailabilityReplyTests {
    private func decode(_ json: String) throws -> FilterAvailabilityReply {
        try WireCoding.decoder.decode(FilterAvailabilityReply.self, from: Data(json.utf8))
    }

    @Test("a known damaged-state answer is kept")
    func aKnownAnswerIsKept() throws {
        let reply = try decode(#"{"failMode":"allow","protection":"closed","damagedStateDefault":"block"}"#)
        #expect(reply.protection == .closed)
        #expect(reply.damagedStateDefault == .block)
    }

    @Test("an answer or protection from a later version is nil, and the fail mode still counts")
    func anUnknownValueIsNoAnswer() throws {
        let reply = try decode(#"{"failMode":"denyAll","protection":"someday","damagedStateDefault":"askFirst"}"#)
        #expect(reply.failMode == .denyAll)
        #expect(reply.protection == nil)
        #expect(reply.damagedStateDefault == nil, "not answered")
    }

    @Test("no answer at all is nil")
    func noAnswerIsNil() throws {
        let reply = try decode(#"{"failMode":"allow"}"#)
        #expect(reply == FilterAvailabilityReply(failMode: .allow))
    }
}
