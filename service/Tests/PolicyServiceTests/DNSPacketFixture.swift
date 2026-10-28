import Foundation

/// Minimal DNS packet builder for tests; independent of the parser under test.
enum DNSPacketFixture {
    struct Record {
        var owner: String
        var type: UInt16
        var ttl: UInt32
        var data: [UInt8]
    }
    static func name(_ value: String) -> [UInt8] {
        var out: [UInt8] = []
        for label in value.split(separator: ".") {
            out.append(UInt8(label.utf8.count))
            out += Array(label.utf8)
        }
        return out + [0]
    }
    static func a(_ owner: String, _ address: [UInt8], ttl: UInt32 = 60) -> Record { Record(owner: owner, type: 1, ttl: ttl, data: address) }
    static func cname(_ owner: String, _ target: String, ttl: UInt32 = 60) -> Record { Record(owner: owner, type: 5, ttl: ttl, data: name(target)) }
    static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 255)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
    static func query(_ host: String, type: UInt16 = 1, id: UInt16 = 0x4242) -> Data {
        Data(u16(id) + u16(0x0100) + u16(1) + u16(0) + u16(0) + u16(0) + name(host) + u16(type) + u16(1))
    }
    static func response(to query: Data, answers: [Record], rcode: UInt16 = 0) -> Data {
        let question = Array(query[12...])
        var out = Array(query.prefix(2)) + u16(0x8180 | rcode) + u16(1) + u16(UInt16(answers.count)) + u16(0) + u16(0) + question
        for record in answers { out += name(record.owner) + u16(record.type) + u16(1) + u32(record.ttl) + u16(UInt16(record.data.count)) + record.data }
        return Data(out)
    }
}
