import Foundation
import Darwin

public enum DNSWireError: Error, Equatable {
    case truncated, invalidHeader, excessiveRecords, invalidLabel, compressionLoop, invalidPointer, nameTooLong, invalidRecordLength, trailingBytes
}

/// Label identity is retained even when a valid DNS label is not a usable hostname.
public struct DNSName: Hashable, Sendable {
    public let labels: [Data]
    init(labels: [Data]) { self.labels = labels }
    /// Letters, digits, hyphen and underscore, as `HostnameNormalizer` accepts, so a rule on `_dmarc.example.com` can be attributed (BUG-CORE-07).
    public var canonicalHostname: String? {
        guard !labels.isEmpty else { return nil }
        var parts: [String] = []
        for label in labels {
            let bytes = Array(label)
            guard !bytes.isEmpty, bytes.first != 45, bytes.last != 45,
                bytes.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                let part = String(data: label, encoding: .ascii)
            else { return nil }
            parts.append(part)
        }
        return parts.joined(separator: ".")
    }
    func isWithin(_ zone: DNSName) -> Bool {
        labels.count >= zone.labels.count && Array(labels.suffix(zone.labels.count)) == zone.labels
    }
}

public struct DNSQuestion: Equatable, Sendable {
    public let name: DNSName
    public let type: UInt16
    public let recordClass: UInt16
}
public struct DNSSOA: Sendable {
    public let primaryServer: DNSName
    public let responsibleMailbox: DNSName
    public let serial: UInt32
    public let refresh: UInt32
    public let retry: UInt32
    public let expire: UInt32
    public let minimum: UInt32
}
public enum DNSRecordValue: Sendable {
    case address(String), cname(DNSName), soa(DNSSOA), opaque(Data)
}
public struct DNSResourceRecord: Sendable {
    public let name: DNSName
    public let type: UInt16
    public let recordClass: UInt16
    public let ttl: UInt32
    public let value: DNSRecordValue
}
public struct DNSMessage: Sendable {
    public let transactionID: UInt16
    public let flags: UInt16
    public let questions: [DNSQuestion]
    public let answers: [DNSResourceRecord]
    public let authorities: [DNSResourceRecord]
    public let additionals: [DNSResourceRecord]
    public var isResponse: Bool { flags & 0x8000 != 0 }
    public var opcode: UInt16 { (flags >> 11) & 15 }
    public var isTruncated: Bool { flags & 0x0200 != 0 }
    public var responseCode: UInt16 {
        let extended = additionals.first(where: { $0.type == 41 }).map { UInt16($0.ttl >> 24) } ?? 0
        return extended << 4 | (flags & 15)
    }
    /// A resolver's AD assertion is reported as a flag, never treated as local DNSSEC validation.
    public var resolverAssertedAuthenticatedData: Bool { flags & 0x0020 != 0 }
}

public enum DNSWireParser {
    /// Parses one DNS message, excluding a TCP length prefix. No socket is opened.
    public static func parse(_ data: Data) throws -> DNSMessage {
        guard data.count >= 12 else { throw DNSWireError.truncated }
        guard data.count <= 65_535 else { throw DNSWireError.invalidHeader }
        var reader = DNSReader(bytes: Array(data))
        let id = try reader.u16()
        let flags = try reader.u16()
        let questionCount = Int(try reader.u16())
        let answerCount = Int(try reader.u16())
        let authorityCount = Int(try reader.u16())
        let additionalCount = Int(try reader.u16())
        guard questionCount <= 128, answerCount + authorityCount + additionalCount <= 4096 else { throw DNSWireError.excessiveRecords }
        var questions: [DNSQuestion] = []
        for _ in 0..<questionCount {
            let name = try reader.name()
            questions.append(DNSQuestion(name: name, type: try reader.u16(), recordClass: try reader.u16()))
        }
        func records(_ count: Int) throws -> [DNSResourceRecord] {
            var result: [DNSResourceRecord] = []
            for _ in 0..<count { result.append(try reader.record()) }
            return result
        }
        let answers = try records(answerCount)
        let authorities = try records(authorityCount)
        let additionals = try records(additionalCount)
        guard reader.offset == data.count else { throw DNSWireError.trailingBytes }
        return DNSMessage(transactionID: id, flags: flags, questions: questions, answers: answers, authorities: authorities, additionals: additionals)
    }

    static func addressString(_ bytes: [UInt8]) throws -> String {
        if bytes.count == 4 { return bytes.map(String.init).joined(separator: ".") }
        guard bytes.count == 16 else { throw DNSWireError.invalidRecordLength }
        // One form for a mapped address, as `IPAddress` reads it (BUG-CORE-05), so lookups find what a response stored.
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return bytes[12...].map(String.init).joined(separator: ".") }
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let success = bytes.withUnsafeBytes { source in inet_ntop(AF_INET6, source.baseAddress, &output, socklen_t(output.count)) != nil }
        guard success else { throw DNSWireError.invalidRecordLength }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

private struct DNSReader {
    let bytes: [UInt8]
    var offset = 0
    mutating func u16() throws -> UInt16 {
        guard offset + 2 <= bytes.count else { throw DNSWireError.truncated }
        defer { offset += 2 }
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
    mutating func u32() throws -> UInt32 {
        let high = try u16()
        let low = try u16()
        return UInt32(high) << 16 | UInt32(low)
    }
    mutating func name() throws -> DNSName {
        var cursor = offset
        var consumedEnd: Int?
        var labels: [Data] = []
        var visited: Set<Int> = []
        var wireLength = 1
        for _ in 0..<256 {
            guard cursor < bytes.count else { throw DNSWireError.truncated }
            guard visited.insert(cursor).inserted else { throw DNSWireError.compressionLoop }
            let length = Int(bytes[cursor])
            if length == 0 {
                offset = consumedEnd ?? cursor + 1
                return DNSName(labels: labels)
            }
            if length & 0xc0 == 0xc0 {
                guard cursor + 1 < bytes.count else { throw DNSWireError.truncated }
                let pointer = (length & 0x3f) << 8 | Int(bytes[cursor + 1])
                guard pointer >= 12, pointer < bytes.count else { throw DNSWireError.invalidPointer }
                if pointer == cursor { throw DNSWireError.compressionLoop }
                guard pointer < cursor else { throw DNSWireError.invalidPointer }
                if consumedEnd == nil { consumedEnd = cursor + 2 }
                cursor = pointer
            } else {
                guard length & 0xc0 == 0, length <= 63 else { throw DNSWireError.invalidLabel }
                guard cursor + 1 + length <= bytes.count else { throw DNSWireError.truncated }
                wireLength += length + 1
                guard wireLength <= 255 else { throw DNSWireError.nameTooLong }
                labels.append(Data(bytes[(cursor + 1)..<(cursor + 1 + length)].map { (65...90).contains($0) ? $0 + 32 : $0 }))
                cursor += length + 1
            }
        }
        throw DNSWireError.compressionLoop
    }
    mutating func record() throws -> DNSResourceRecord {
        let owner = try name()
        let type = try u16()
        let recordClass = try u16()
        let ttl = try u32()
        let length = Int(try u16())
        let end = offset + length
        guard end <= bytes.count else { throw DNSWireError.truncated }
        let value: DNSRecordValue
        switch recordClass == 1 ? type : 0 {
        case 1, 28:
            guard length == (type == 1 ? 4 : 16) else { throw DNSWireError.invalidRecordLength }
            value = .address(try DNSWireParser.addressString(Array(bytes[offset..<end])))
            offset = end
        case 5:
            value = .cname(try name())
        case 6:
            let primary = try name()
            let mailbox = try name()
            value = .soa(
                DNSSOA(
                    primaryServer: primary, responsibleMailbox: mailbox, serial: try u32(), refresh: try u32(), retry: try u32(), expire: try u32(),
                    minimum: try u32()))
        default:
            value = .opaque(Data(bytes[offset..<end]))
            offset = end
        }
        guard offset == end else { throw DNSWireError.invalidRecordLength }
        return DNSResourceRecord(name: owner, type: type, recordClass: recordClass, ttl: ttl, value: value)
    }
}
