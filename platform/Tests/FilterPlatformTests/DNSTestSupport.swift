import Foundation
import DNSResolver
@testable import DNSProxyCore
@testable import FilterPlatform

/// Independent DNS packet builder, so the parser under test never validates its own fixtures.
enum DNS {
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
    static func u16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 255)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
    static func a(_ owner: String, _ last: UInt8, ttl: UInt32 = 60) -> Record { Record(owner: owner, type: 1, ttl: ttl, data: [192, 0, 2, last]) }
    static func cname(_ owner: String, _ target: String, ttl: UInt32 = 60) -> Record { Record(owner: owner, type: 5, ttl: ttl, data: name(target)) }
    static func query(_ host: String, type: UInt16 = 1, id: UInt16 = 0x4242, edns: UInt16? = nil, flags: UInt16 = 0x0100) -> Data {
        var out = u16(id) + u16(flags) + u16(1) + u16(0) + u16(0) + u16(edns == nil ? 0 : 1) + name(host) + u16(type) + u16(1)
        if let edns { out += [0, 0, 41] + u16(edns) + [0, 0, 0, 0, 0, 0] }
        return Data(out)
    }
    static func response(to query: Data, answers: [Record], rcode: UInt16 = 0, id: UInt16? = nil) -> Data {
        var question = Array(query[12...])
        // Drop any OPT record the query carried; only the question section is echoed.
        if let end = DNSReplyBuilder.questionBytes(in: query)?.count { question = Array(query[12..<(12 + end)]) }
        let identifier = id.map(u16) ?? Array(query.prefix(2))
        var out = identifier + u16(0x8180 | rcode) + u16(1) + u16(UInt16(answers.count)) + u16(0) + u16(0) + question
        for record in answers { out += name(record.owner) + u16(record.type) + u16(1) + u32(record.ttl) + u16(UInt16(record.data.count)) + record.data }
        return Data(out)
    }
    static func flags(_ packet: Data) -> UInt16 { UInt16(packet[2]) << 8 | UInt16(packet[3]) }
    static func count(_ packet: Data, at index: Int) -> Int { Int(packet[index]) << 8 | Int(packet[index + 1]) }
    static func id(_ packet: Data) -> UInt16 { UInt16(packet[0]) << 8 | UInt16(packet[1]) }
    static func rcode(_ packet: Data) -> UInt16 { flags(packet) & 15 }
}

let testResolver = try! ResolverEndpoint(kind: .udp, host: "192.0.2.53")

final class ScriptedUpstream: DNSUpstream, @unchecked Sendable {
    typealias Script = @Sendable (Data) async throws -> Data
    private let script: Script
    private let lock = NSLock()
    private var queries: [Data] = []
    init(_ script: @escaping Script) { self.script = script }
    var received: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return queries
    }
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        lock.withLock { queries.append(query) }
        return DNSUpstreamAnswer(response: try await script(query), endpoint: testResolver)
    }
    /// Answers every query with one A record for the queried name.
    static func answering(_ address: UInt8 = 9) -> ScriptedUpstream {
        ScriptedUpstream { query in
            let host = String(DNSNameFixture.firstQuestionName(query))
            return DNS.response(to: query, answers: [DNS.a(host, address)])
        }
    }
}
enum DNSNameFixture {
    static func firstQuestionName(_ query: Data) -> String {
        var labels: [String] = []
        var offset = 12
        while query[offset] != 0 {
            let length = Int(query[offset])
            labels.append(String(decoding: query[(offset + 1)..<(offset + 1 + length)], as: UTF8.self))
            offset += 1 + length
        }
        return labels.joined(separator: ".")
    }
}

final class RecordingSink: DNSObservationSink, @unchecked Sendable {
    typealias Behavior = @Sendable (DNSExchangeObservation) async -> Bool
    private let lock = NSLock()
    private var items: [DNSExchangeObservation] = []
    private let behavior: Behavior
    init(_ behavior: @escaping Behavior = { _ in true }) { self.behavior = behavior }
    var observations: [DNSExchangeObservation] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
    func record(_ observation: DNSExchangeObservation) async -> Bool {
        lock.withLock { items.append(observation) }
        return await behavior(observation)
    }
}
