import Foundation
import CryptoKit

public struct DNSObservationScope: Hashable, Sendable {
    public let processInstanceID: String
    public let userID: UInt32
    public let networkID: String
    public init(processInstanceID: String, userID: UInt32, networkID: String) throws {
        guard !processInstanceID.isEmpty, !networkID.isEmpty else {
            throw PolicyError.invalid("DNS attribution requires process-instance and network identity")
        }
        self.processInstanceID = processInstanceID
        self.userID = userID
        self.networkID = networkID
    }
}
public enum DNSObservedTransport: String, Sendable { case udp, tcp, tls, https, quic }
/// The resolver a DNS exchange went to. Address-configured resolvers carry a numeric `address`. Hostname-configured
/// resolvers (the usual DoT, DoH and DoQ case) carry the server name and, when known, a bootstrap IP address;
/// they are no longer recorded as `0.0.0.0`. Identity is the tuple (server name, bootstrap address, port, transport).
public struct DNSResolverEndpoint: Hashable, Sendable {
    /// Placeholder returned by `address` for a named resolver without a bootstrap address. It is not part of the identity.
    public static let unspecifiedAddress = "0.0.0.0"
    /// Lowercase ACE server name, or nil for an address-configured resolver.
    public let serverName: String?
    /// Canonical numeric address: the resolver itself, or the bootstrap address of a named server.
    public let bootstrapAddress: String?
    public let port: UInt16
    public let transport: DNSObservedTransport
    /// Source-compatible accessor: the numeric address, or `unspecifiedAddress` for a named resolver with none.
    public var address: String { bootstrapAddress ?? Self.unspecifiedAddress }
    /// A resolver configured by numeric address (unchanged behaviour).
    public init(address: String, port: UInt16 = 53, transport: DNSObservedTransport = .udp) throws {
        guard let parsed = IPAddress(address), port > 0 else { throw PolicyError.invalid("DNS resolver requires a numeric IP and nonzero port") }
        self.serverName = nil
        self.bootstrapAddress = try DNSWireParser.addressString(parsed.bytes)
        self.port = port
        self.transport = transport
    }
    /// A resolver configured by server name, with an optional numeric bootstrap address.
    public init(serverName: String, bootstrapAddress: String? = nil, port: UInt16 = 53, transport: DNSObservedTransport = .udp) throws {
        guard port > 0, let name = HostnameNormalizer.aceName(serverName, trailingDot: .stripOne), IPAddress(name) == nil else {
            throw PolicyError.invalid("DNS resolver requires a valid server name and nonzero port")
        }
        var bootstrap: String? = nil
        if let bootstrapAddress {
            guard let parsed = IPAddress(bootstrapAddress) else { throw PolicyError.invalid("DNS resolver bootstrap address must be numeric") }
            bootstrap = try DNSWireParser.addressString(parsed.bytes)
        }
        self.serverName = name
        self.bootstrapAddress = bootstrap
        self.port = port
        self.transport = transport
    }
    /// Accepts either form: a numeric `hostOrAddress` is an address, anything else is a server name.
    /// A bootstrap address given with a numeric host must equal it.
    public init(hostOrAddress: String, bootstrapAddress: String? = nil, port: UInt16 = 53, transport: DNSObservedTransport = .udp) throws {
        if let parsed = IPAddress(hostOrAddress) {
            let canonical = try DNSWireParser.addressString(parsed.bytes)
            if let bootstrapAddress {
                guard let other = IPAddress(bootstrapAddress), try DNSWireParser.addressString(other.bytes) == canonical else {
                    throw PolicyError.invalid("DNS resolver bootstrap address disagrees with its numeric host")
                }
            }
            try self.init(address: canonical, port: port, transport: transport)
        } else {
            try self.init(serverName: hostOrAddress, bootstrapAddress: bootstrapAddress, port: port, transport: transport)
        }
    }
}
public struct DNSQueryToken: Hashable, Sendable { let id: UUID }
public struct DNSAttributionProvenance: Sendable {
    public let question: DNSQuestion
    public let transactionID: UInt16
    public let resolver: DNSResolverEndpoint
    public let querySHA256: String
    public let responseSHA256: String
    public let receivedAt: Date
    public let resolverAssertedAuthenticatedData: Bool
}
public struct DNSHostnameAttribution: Sendable {
    public let hostname: String
    public let address: String
    public let expiresAt: Date
    public let cnameChain: [String]
    public let provenance: DNSAttributionProvenance
}
public enum DNSNegativeKind: String, Sendable { case nameError, noData }
public enum DNSCacheError: Error, Equatable {
    case unsupportedQuery, pendingCapacity, attributionCapacity, unknownQuery, scopeMismatch, resolverMismatch, transactionMismatch, questionMismatch,
        expiredQuery, invalidResponse, ambiguousCNAME, cnameLoop
}
public enum DNSObservationOutcome: Sendable {
    /// `chain` is the queried name and the aliases it led through, in canonical form; `addresses` are the first canonical addresses of the
    /// last one (`DNSHostnameCache.maximumAddressesPerAnswer`), including those with a zero TTL, which the cache itself does not keep.
    case positive(chain: [String], addresses: Set<String>)
    /// The resolver answered with aliases only and leaves their addresses to another query. The cache keeps nothing.
    case alias(chain: [String])
    case negative(DNSNegativeKind), uncacheable
}

private struct DNSOrigin: Hashable {
    let scope: DNSObservationScope
    let question: DNSQuestionKey
}
private struct DNSQuestionKey: Hashable {
    let name: DNSName
    let type: UInt16
}
private struct DNSPendingQuery {
    let scope: DNSObservationScope
    let resolver: DNSResolverEndpoint
    let message: DNSMessage
    let digest: String
    let sentAt: Date
    let expiresAt: Date
}
/// The positive answers by question, with the two things needed too often to work out each time: the questions that led to an
/// address, and the number of attributions. Every change goes through the subscript, which keeps them in step.
private struct DNSPositiveAnswers {
    private(set) var byOrigin: [DNSOrigin: [DNSHostnameAttribution]] = [:]
    private var originsByAddress: [String: Set<DNSOrigin>] = [:]
    private(set) var attributionCount = 0

    subscript(origin: DNSOrigin) -> [DNSHostnameAttribution]? {
        get { byOrigin[origin] }
        set {
            let old = byOrigin[origin] ?? []
            for entry in old {
                originsByAddress[entry.address]?.remove(origin)
                if originsByAddress[entry.address]?.isEmpty == true { originsByAddress.removeValue(forKey: entry.address) }
            }
            byOrigin[origin] = newValue
            for entry in newValue ?? [] { originsByAddress[entry.address, default: []].insert(origin) }
            attributionCount += (newValue?.count ?? 0) - old.count
        }
    }
    func entries(at address: String) -> [(origin: DNSOrigin, entry: DNSHostnameAttribution)] {
        (originsByAddress[address] ?? []).flatMap { origin in (byOrigin[origin] ?? []).filter { $0.address == address }.map { (origin, $0) } }
    }
}

/// DNS-correlated attribution, scoped to a process instance/user/network. This is not
/// cryptographic DNS validation, interception, or proof that an endpoint owns a name.
public actor DNSHostnameCache {
    private var pending: [DNSQueryToken: DNSPendingQuery] = [:]
    private var positive = DNSPositiveAnswers()
    /// When each negative answer came and expires. No lookup reads one: they take room among the origins, so they decide what is evicted, and
    /// an older answer that is told again does not replace them.
    private var negative: [DNSOrigin: (receivedAt: Date, expiresAt: Date)] = [:]
    private let queryTimeout: TimeInterval
    private let positiveTTLMaximum: UInt32
    private let negativeTTLMaximum: UInt32
    private let maximumPending: Int
    private let maximumOrigins: Int
    private let maximumAttributions: Int
    /// Expired answers are swept out this often, not on every call: a sweep visits every entry, and lookups are part of admitting a
    /// connection. No expired answer is returned in between, because every read compares its expiry itself.
    private static let sweepInterval: TimeInterval = 10
    /// So many addresses of one answer are kept, the first ones. A name has a handful; a 64 KB answer has room for thousands, and each is
    /// kept once per alias, so a single one could push out what everybody else looked up.
    static let maximumAddressesPerAnswer = 64
    private var lastSweep = Date.distantPast

    public init(
        queryTimeout: TimeInterval = 10, positiveTTLMaximum: UInt32 = 86_400, negativeTTLMaximum: UInt32 = 300, maximumPending: Int = 1024,
        maximumOrigins: Int = 16_384, maximumAttributions: Int = 65_536
    ) throws {
        guard queryTimeout.isFinite, queryTimeout > 0, maximumPending > 0, maximumOrigins > 0, maximumAttributions > 0 else {
            throw PolicyError.invalid("Invalid DNS cache bounds")
        }
        self.queryTimeout = queryTimeout
        self.positiveTTLMaximum = positiveTTLMaximum
        self.negativeTTLMaximum = negativeTTLMaximum
        self.maximumPending = maximumPending
        self.maximumOrigins = maximumOrigins
        self.maximumAttributions = maximumAttributions
    }

    public func registerQuery(_ packet: Data, scope: DNSObservationScope, resolver: DNSResolverEndpoint, at now: Date) throws -> DNSQueryToken {
        expireIfDue(at: now)
        let message = try DNSWireParser.parse(packet)
        guard !message.isResponse, message.opcode == 0, !message.isTruncated, message.questions.count == 1,
            message.questions[0].recordClass == 1, [UInt16(1), 28].contains(message.questions[0].type),
            message.questions[0].name.canonicalHostname != nil, message.answers.isEmpty, message.authorities.isEmpty,
            message.responseCode == 0, message.additionals.count <= 1, message.additionals.allSatisfy({ $0.type == 41 })
        else { throw DNSCacheError.unsupportedQuery }
        guard pending.count < maximumPending else { throw DNSCacheError.pendingCapacity }
        let token = DNSQueryToken(id: UUID())
        pending[token] = DNSPendingQuery(
            scope: scope, resolver: resolver, message: message, digest: Self.digest(packet), sentAt: now, expiresAt: now.addingTimeInterval(queryTimeout))
        return token
    }

    /// - Parameter isRetold: the answer is told again, as after a restart, and `now` is when it came. It does not replace a newer one.
    public func observeResponse(
        _ packet: Data, for token: DNSQueryToken, scope: DNSObservationScope, resolver: DNSResolverEndpoint, at now: Date, isRetold: Bool = false
    ) throws -> DNSObservationOutcome {
        guard let query = pending[token] else { throw DNSCacheError.unknownQuery }
        guard now >= query.sentAt, now < query.expiresAt else {
            pending.removeValue(forKey: token)
            throw DNSCacheError.expiredQuery
        }
        guard query.scope == scope else { throw DNSCacheError.scopeMismatch }
        guard query.resolver == resolver else { throw DNSCacheError.resolverMismatch }
        let response = try DNSWireParser.parse(packet)
        guard response.isResponse, response.opcode == 0, !response.isTruncated, response.additionals.filter({ $0.type == 41 }).count <= 1 else {
            throw DNSCacheError.invalidResponse
        }
        guard response.transactionID == query.message.transactionID else { throw DNSCacheError.transactionMismatch }
        guard response.questions == query.message.questions else { throw DNSCacheError.questionMismatch }
        let question = query.message.questions[0]
        let origin = DNSOrigin(scope: scope, question: DNSQuestionKey(name: question.name, type: question.type))
        let provenance = DNSAttributionProvenance(
            question: question, transactionID: response.transactionID, resolver: resolver, querySHA256: query.digest, responseSHA256: Self.digest(packet),
            receivedAt: now, resolverAssertedAuthenticatedData: response.resolverAssertedAuthenticatedData)
        // SERVFAIL/refusal/etc. do not erase valid cached attribution.
        guard response.responseCode == 0 || response.responseCode == 3 else {
            pending.removeValue(forKey: token)
            return .uncacheable
        }
        var chain = [question.name]
        var current = question.name
        var visited: Set<DNSName> = [question.name]
        var chainTTL = positiveTTLMaximum
        for _ in 0..<16 {
            let records = response.answers.filter { $0.recordClass == 1 && $0.name == current }
            let cnames = records.compactMap { record -> (DNSName, UInt32)? in
                if case .cname(let name) = record.value { return (name, record.ttl) }
                return nil
            }
            if cnames.isEmpty { break }
            guard Set(cnames.map(\.0)).count == 1, !records.contains(where: { $0.type == 1 || $0.type == 28 }) else { throw DNSCacheError.ambiguousCNAME }
            let target = cnames[0].0
            guard visited.insert(target).inserted else { throw DNSCacheError.cnameLoop }
            chainTTL = min(chainTTL, cnames.map(\.1).min() ?? 0)
            chain.append(target)
            current = target
            if chain.count == 17, response.answers.contains(where: { $0.name == current && $0.type == 5 }) { throw DNSCacheError.cnameLoop }
        }
        let addresses = response.answers.filter { $0.recordClass == 1 && $0.name == current && $0.type == question.type }
        guard response.responseCode != 3 || addresses.isEmpty else { throw DNSCacheError.invalidResponse }
        // An alias that is no usable hostname is only left out: the address still belongs to the name that was asked for.
        let chainNames = chain.compactMap(\.canonicalHostname)
        if response.responseCode == 0, !addresses.isEmpty {
            var uniqueEntries: [String: DNSHostnameAttribution] = [:]
            var answered: Set<String> = []
            let answerTTL = addresses.map(\.ttl).min() ?? 0
            for record in addresses {
                guard case .address(let address) = record.value else { continue }
                answered.insert(address)
                if answered.count > Self.maximumAddressesPerAnswer {
                    answered.remove(address)
                    break
                }
                let ttl = min(chainTTL, answerTTL)
                guard ttl > 0 else { continue }
                for name in chainNames {
                    uniqueEntries[name + "\0" + address] = DNSHostnameAttribution(
                        hostname: name, address: address, expiresAt: now.addingTimeInterval(TimeInterval(ttl)), cnameChain: chainNames, provenance: provenance)
                }
            }
            let entries = Array(uniqueEntries.values)
            guard entries.count <= maximumAttributions else { throw DNSCacheError.attributionCapacity }
            expireIfDue(at: now)
            if isRetold, hasAnswer(for: origin, newerThan: now) {
                pending.removeValue(forKey: token)
                return .positive(chain: chainNames, addresses: answered)
            }
            if !entries.isEmpty { enforceCapacity(for: origin, incomingEntries: entries.count) }
            // Replace the question's old address mappings on rebinding rather than accumulate stale IPs.
            positive[origin] = entries.isEmpty ? nil : entries
            negative.removeValue(forKey: origin)
            negative.removeValue(forKey: DNSOrigin(scope: scope, question: DNSQuestionKey(name: question.name, type: 0)))
            pending.removeValue(forKey: token)
            return .positive(chain: chainNames, addresses: answered)
        }
        let negativeTTLs = response.authorities.compactMap { record -> UInt32? in
            guard record.recordClass == 1, question.name.isWithin(record.name), case .soa(let soa) = record.value else { return nil }
            return min(record.ttl, soa.minimum, negativeTTLMaximum)
        }
        guard let ttl = negativeTTLs.min() else {
            pending.removeValue(forKey: token)
            return response.responseCode == 0 && chainNames.count > 1 ? .alias(chain: chainNames) : .uncacheable
        }
        let kind: DNSNegativeKind = response.responseCode == 3 ? .nameError : .noData
        expireIfDue(at: now)
        if kind == .nameError {
            // Every type an answer can be kept under: A, AAAA, and 0 for "the name does not exist".
            for type in [UInt16(1), 28, 0] {
                let gone = DNSOrigin(scope: scope, question: DNSQuestionKey(name: question.name, type: type))
                if isRetold, hasAnswer(for: gone, newerThan: now) { continue }
                positive[gone] = nil
                negative.removeValue(forKey: gone)
            }
        } else if !(isRetold && hasAnswer(for: origin, newerThan: now)) {
            positive[origin] = nil
            negative.removeValue(forKey: origin)
            negative.removeValue(forKey: DNSOrigin(scope: scope, question: DNSQuestionKey(name: question.name, type: 0)))
        }
        let negativeOrigin = DNSOrigin(scope: scope, question: DNSQuestionKey(name: question.name, type: kind == .nameError ? 0 : question.type))
        if ttl > 0, !(isRetold && hasAnswer(for: negativeOrigin, newerThan: now)) {
            enforceCapacity(for: negativeOrigin)
            negative[negativeOrigin] = (now, now.addingTimeInterval(TimeInterval(ttl)))
        }
        pending.removeValue(forKey: token)
        return .negative(kind)
    }

    /// Forgets a query whose response was refused, when no other one will come for it. It would hold its place until it expires.
    public func abandon(_ token: DNSQueryToken) { pending.removeValue(forKey: token) }

    public func names(for address: String, scope: DNSObservationScope, at now: Date) throws -> [DNSHostnameAttribution] {
        guard let ip = IPAddress(address) else { throw PolicyError.invalid("Lookup requires numeric IP address") }
        let canonical = try DNSWireParser.addressString(ip.bytes)
        expireIfDue(at: now)
        let found = positive.entries(at: canonical).filter { $0.origin.scope == scope && $0.entry.expiresAt > now && $0.entry.provenance.receivedAt <= now }
        return found.map(\.entry).sorted { lhs, rhs in
            lhs.hostname == rhs.hostname ? lhs.expiresAt > rhs.expiresAt : lhs.hostname < rhs.hostname
        }
    }

    public func flush(scope: DNSObservationScope? = nil) {
        guard let scope else {
            pending.removeAll()
            positive = DNSPositiveAnswers()
            negative.removeAll()
            return
        }
        pending = pending.filter { $0.value.scope != scope }
        for origin in positive.byOrigin.keys.filter({ $0.scope == scope }) { positive[origin] = nil }
        negative = negative.filter { $0.key.scope != scope }
    }
    public func expire(at now: Date) {
        lastSweep = now
        pending = pending.filter { $0.value.expiresAt > now }
        let stale = positive.byOrigin.filter { $0.value.contains { $0.expiresAt <= now } }
        for (origin, entries) in stale {
            let active = entries.filter { $0.expiresAt > now }
            positive[origin] = active.isEmpty ? nil : active
        }
        negative = negative.filter { $0.value.expiresAt > now }
    }
    private func expireIfDue(at now: Date) {
        // Unanswered queries are few and count against their bound, so they go at once. A clock that was set back sweeps again.
        pending = pending.filter { $0.value.expiresAt > now }
        if !(0..<Self.sweepInterval).contains(now.timeIntervalSince(lastSweep)) { expire(at: now) }
    }
    /// Whether something that came after `date` answers the question, or says that its name does not exist.
    private func hasAnswer(for origin: DNSOrigin, newerThan date: Date) -> Bool {
        if let entries = positive[origin], entries.contains(where: { $0.provenance.receivedAt > date }) { return true }
        let name = DNSOrigin(scope: origin.scope, question: DNSQuestionKey(name: origin.question.name, type: 0))
        return [origin, name].contains { negative[$0].map { $0.receivedAt > date } ?? false }
    }
    private func enforceCapacity(for origin: DNSOrigin, incomingEntries: Int = 0) {
        func overLimit() -> Bool {
            let addsOrigin = positive[origin] == nil && negative[origin] == nil ? 1 : 0
            return positive.byOrigin.count + negative.count + addsOrigin > maximumOrigins
                || positive.attributionCount - (positive[origin]?.count ?? 0) + incomingEntries > maximumAttributions
        }
        guard overLimit() else { return }
        // Put in order once: one answer can push out hundreds, and connections wait for this actor meanwhile.
        let expiries =
            positive.byOrigin.map { (origin: $0.key, at: $0.value.map(\.expiresAt).min() ?? .distantPast) }
            + negative.map { (origin: $0.key, at: $0.value.expiresAt) }
        for oldest in expiries.sorted(by: { $0.at < $1.at }) where overLimit() {
            // An origin is in one of the two only.
            positive[oldest.origin] = nil
            negative.removeValue(forKey: oldest.origin)
        }
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
