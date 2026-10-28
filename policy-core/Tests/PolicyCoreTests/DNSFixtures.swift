import Foundation

struct DNSFixture {
    enum Value { case a([UInt8]), aaaa([UInt8]), cname(String), soa(zone: String, minimum: UInt32), opaque(type: UInt16, bytes: [UInt8]) }
    struct Record {
        var owner: String
        var ttl: UInt32
        var value: Value
    }
    var bytes: [UInt8] = []
    var offsets: [String: Int] = [:]
    mutating func u16(_ n: UInt16) { bytes += [UInt8(n >> 8), UInt8(n & 255)] }
    mutating func u32(_ n: UInt32) {
        u16(UInt16(n >> 16))
        u16(UInt16(n & 65535))
    }
    mutating func name(_ value: String) {
        if let existing = offsets[value], existing < 16384 {
            u16(UInt16(existing) | 0xc000)
            return
        }
        offsets[value] = bytes.count
        for label in value.split(separator: ".") {
            bytes.append(UInt8(label.utf8.count))
            bytes += label.utf8
        }
        bytes.append(0)
    }
    mutating func record(_ record: Record) {
        name(record.owner)
        let type: UInt16
        switch record.value {
        case .a: type = 1
        case .aaaa: type = 28
        case .cname: type = 5
        case .soa: type = 6
        case .opaque(let raw, _): type = raw
        }
        u16(type)
        u16(1)
        u32(record.ttl)
        let lengthPosition = bytes.count
        u16(0)
        let start = bytes.count
        switch record.value {
        case .a(let address), .aaaa(let address): bytes += address
        case .cname(let target): name(target)
        case .soa(let zone, let minimum):
            name("ns." + zone)
            name("hostmaster." + zone)
            u32(1)
            u32(3600)
            u32(600)
            u32(86400)
            u32(minimum)
        case .opaque(_, let data): bytes += data
        }
        let length = bytes.count - start
        bytes[lengthPosition] = UInt8(length >> 8)
        bytes[lengthPosition + 1] = UInt8(length & 255)
    }
    static func query(_ hostname: String = "app.example", type: UInt16 = 1, id: UInt16 = 0x1234) -> Data {
        packet(hostname, type: type, id: id, flags: 0x0100)
    }
    static func response(
        _ hostname: String = "app.example", type: UInt16 = 1, id: UInt16 = 0x1234, code: UInt16 = 0, answers: [Record] = [], authorities: [Record] = [],
        additionals: [Record] = []
    ) -> Data {
        packet(hostname, type: type, id: id, flags: 0x8180 | code, answers: answers, authorities: authorities, additionals: additionals)
    }
    static func packet(
        _ hostname: String, type: UInt16, id: UInt16, flags: UInt16, answers: [Record] = [], authorities: [Record] = [], additionals: [Record] = []
    ) -> Data {
        var builder = DNSFixture()
        builder.u16(id)
        builder.u16(flags)
        builder.u16(1)
        builder.u16(UInt16(answers.count))
        builder.u16(UInt16(authorities.count))
        builder.u16(UInt16(additionals.count))
        builder.name(hostname)
        builder.u16(type)
        builder.u16(1)
        for record in answers + authorities + additionals { builder.record(record) }
        return Data(builder.bytes)
    }
}
