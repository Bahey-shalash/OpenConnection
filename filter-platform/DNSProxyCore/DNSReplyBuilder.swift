import Foundation

/// DNS response codes used by this proxy.
enum DNSResponseCode: UInt16 { case noError = 0, formatError = 1, serverFailure = 2, nameError = 3, notImplemented = 4, refused = 5 }

/// Wire helpers. Replies copy the client's raw question bytes so 0x20 case randomisation survives.
enum DNSReplyBuilder {
    /// Raw bytes of the first question (name, type, class) of a packet. Compression pointers and
    /// extended labels are rejected: a first question cannot legally use them.
    static func questionBytes(in packet: Data) -> Data? {
        let bytes = Array(packet)
        guard bytes.count >= 12 else { return nil }
        var offset = 12
        var total = 1
        while true {
            guard offset < bytes.count else { return nil }
            let length = Int(bytes[offset])
            if length == 0 {
                offset += 1
                break
            }
            guard length & 0xc0 == 0, length <= 63 else { return nil }
            total += length + 1
            guard total <= 255, offset + 1 + length < bytes.count else { return nil }
            offset += 1 + length
        }
        guard offset + 4 <= bytes.count else { return nil }
        return Data(bytes[12..<(offset + 4)])
    }
    private static func optRecord(payload: Int) -> [UInt8] { [0, 0, 41, UInt8(payload >> 8), UInt8(payload & 255), 0, 0, 0, 0, 0, 0] }
    private static func header(id: [UInt8], flags: UInt16, questions: Int, answers: Int = 0, additionals: Int) -> [UInt8] {
        id + [
            UInt8(flags >> 8), UInt8(flags & 255), UInt8(questions >> 8), UInt8(questions & 255), UInt8(answers >> 8), UInt8(answers & 255), 0, 0, 0,
            UInt8(additionals)
        ]
    }
    /// The proxy's own answer for a blocked name: NOERROR, question echoed, and for A `0.0.0.0` or for AAAA `::` (TTL `ttl`).
    /// Every other type (HTTPS/SVCB, CNAME, TXT, ...) gets NOERROR without answers (NODATA), so clients do not retry or fall back to
    /// another resolver on an error. nil when the question cannot be echoed (the caller then resolves normally).
    static func blockedReply(to query: Data, type: UInt16, ttl: UInt32 = 60, ednsPayload: Int? = nil) -> Data? {
        let address: [UInt8]? = type == 1 ? [UInt8](repeating: 0, count: 4) : type == 28 ? [UInt8](repeating: 0, count: 16) : nil
        return localReply(to: query, type: type, address: address, ttl: ttl, ednsPayload: ednsPayload)
    }
    /// The proxy's own answer that the name has no such record: NOERROR, question echoed, no answers.
    static func emptyReply(to query: Data, ednsPayload: Int? = nil) -> Data? { localReply(to: query, type: 0, address: nil, ttl: 0, ednsPayload: ednsPayload) }
    private static func localReply(to query: Data, type: UInt16, address: [UInt8]?, ttl: UInt32, ednsPayload: Int?) -> Data? {
        let bytes = Array(query)
        guard bytes.count >= 12, bytes[4] == 0, bytes[5] == 1, let question = questionBytes(in: query) else { return nil }
        let queryFlags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        // QR, the client's opcode and RD, plus RA because this proxy recurses; rcode NOERROR.
        let flags: UInt16 = 0x8000 | (queryFlags & 0x7900) | 0x0080
        var out = header(id: Array(bytes[0..<2]), flags: flags, questions: 1, answers: address == nil ? 0 : 1, additionals: ednsPayload == nil ? 0 : 1)
        out += Array(question)
        if let address {
            // Name is a compression pointer to the question (offset 12), class IN, then TTL and RDATA.
            out +=
                [
                    0xC0, 0x0C, UInt8(type >> 8), UInt8(type & 255), 0, 1, UInt8(ttl >> 24), UInt8((ttl >> 16) & 255), UInt8((ttl >> 8) & 255),
                    UInt8(ttl & 255), 0, UInt8(address.count)
                ] + address
        }
        if let ednsPayload { out += optRecord(payload: ednsPayload) }
        return Data(out)
    }
    /// Error reply to `query` (at least a 12-byte header). The question is echoed when it is well formed.
    static func errorReply(to query: Data, code: DNSResponseCode, ednsPayload: Int? = nil) -> Data? {
        guard query.count >= 12 else { return nil }
        let bytes = Array(query)
        let queryFlags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        // QR, the client's opcode and RD, plus RA because this proxy recurses.
        let flags: UInt16 = 0x8000 | (queryFlags & 0x7900) | 0x0080 | code.rawValue
        let question = bytes[4] == 0 && bytes[5] == 1 ? questionBytes(in: query) : nil
        var out = header(id: Array(bytes[0..<2]), flags: flags, questions: question == nil ? 0 : 1, additionals: ednsPayload == nil ? 0 : 1)
        if let question { out += Array(question) }
        if let ednsPayload { out += optRecord(payload: ednsPayload) }
        return Data(out)
    }
    /// A truncated (TC) reply that asks the client to retry over TCP: no records, question echoed.
    static func truncatedReply(to query: Data, response: Data, ednsPayload: Int?) -> Data? {
        guard response.count >= 12, let question = questionBytes(in: query) else { return nil }
        let bytes = Array(response)
        // Keep QR/opcode/RD/RA/CD, drop AA, AD and the rcode (the real answer arrives over TCP), set TC.
        let flags = ((UInt16(bytes[2]) << 8 | UInt16(bytes[3])) & ~0x042f) | 0x0200
        var out = header(id: Array(Array(query)[0..<2]), flags: flags, questions: 1, additionals: ednsPayload == nil ? 0 : 1)
        out += Array(question)
        if let ednsPayload { out += optRecord(payload: ednsPayload) }
        return Data(out)
    }
}
