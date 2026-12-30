import Foundation
import Testing

@testable import DNSResolver

/// The framing and the transaction IDs of a DoT connection that carries several questions.
struct DNSLinksTests {
    @Test("messages are split whatever pieces they arrive in", arguments: [1, 2, 7, 1000])
    func messagesAreSplitWhateverPiecesTheyArriveIn(piece: Int) throws {
        let messages = [queryPacket(id: 1, response: true), queryPacket(id: 2, response: true), queryPacket(id: 3, response: true)]
        var stream = try messages.reduce(into: Data()) { try $0.append(DNSFrameDecoder.encode($1)) }
        var decoder = DNSStreamDecoder()
        var read: [Data] = []
        while !stream.isEmpty {
            read += try decoder.append(Data(stream.prefix(piece)))
            stream = Data(stream.dropFirst(piece))
        }
        #expect(read == messages)
    }

    @Test("a length too short for a DNS message is an error")
    func aLengthTooShortIsAnError() {
        var decoder = DNSStreamDecoder()
        #expect(throws: ResolverError.invalidFrame) { try decoder.append(Data([0, 11])) }
    }

    @Test("two questions with the same transaction ID get different ones, and each answer its own back")
    func equalTransactionIDsAreToldApart() {
        var ids = DNSTransactionIDs()
        let sent = [1, 2].map { ids.assign(queryPacket(id: 0xffff), tag: $0) }
        #expect(sent == [queryPacket(id: 0xffff), queryPacket(id: 0)], "a free ID is kept")
        // The third one is a second answer to the same question, which belongs to nobody.
        let read = [UInt16(0), 0xffff, 0].map { ids.resolve(queryPacket(id: $0, response: true)) }
        #expect(read.map { $0?.tag } == [2, 1, nil])
        #expect(read.map { $0?.answer } == [queryPacket(id: 0xffff, response: true), queryPacket(id: 0xffff, response: true), nil])
    }

    @Test("no question goes out when every transaction ID is taken")
    func everyTransactionIDTaken() {
        var ids = DNSTransactionIDs()
        let sent = (0...UInt16.max).count { ids.assign(queryPacket(id: $0), tag: Int($0)) != nil }
        let next = ids.assign(queryPacket(id: 7), tag: 70_000)
        #expect(sent == 65_536)
        #expect(next == nil)
    }
}
