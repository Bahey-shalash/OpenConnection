import Clocks
import Foundation
import PolicyCore
import PolicyWire
import DNSResolver

// Original DNS-proxy logic with no NetworkExtension dependency, so it can be driven by injected
// upstreams, sinks and flow I/O in unit tests without a network or an activated extension.

/// Where the upstream answer came from.
struct DNSUpstreamAnswer: Sendable {
    let response: Data
    let endpoint: ResolverEndpoint
    /// The answer came from the secondary resolver (failover).
    var usedSecondary = false
    /// Set by the router: which route the query took.
    var route: DNSRouteInfo?
}
protocol DNSUpstream: Sendable {
    /// Must return a response whose transaction ID and question match `query`, or throw.
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer
}

/// Production upstream: the resolver package's primary/secondary race over UDP/TCP/DoT/DoH/DoQ.
struct ResolverUpstream: DNSUpstream {
    let resolver: FailoverResolver
    let primary: ResolverEndpoint
    let secondary: ResolverEndpoint?
    let timeout: TimeInterval
    /// `transport` is shared by every upstream the provider builds, so DoH connections are reused across them; nil builds one on `clock`.
    init(
        primary: ResolverEndpoint, secondary: ResolverEndpoint?, secondaryDelay: TimeInterval, timeout: TimeInterval, clock: any WallClock = SystemClock(),
        transport: (any DNSExchangeTransport)? = nil
    ) throws {
        resolver = try FailoverResolver(transport: transport ?? NetworkDNSTransport(clock: clock), secondaryDelay: secondaryDelay, clock: clock)
        self.primary = primary
        self.secondary = secondary
        self.timeout = timeout
    }
    func resolve(_ query: Data) async throws -> DNSUpstreamAnswer {
        let result = try await resolver.resolve(query, primary: primary, secondary: secondary, timeout: timeout)
        return DNSUpstreamAnswer(response: result.response, endpoint: result.endpoint, usedSecondary: result.usedSecondary)
    }
}

/// One completed exchange exactly as the client saw it.
struct DNSExchangeObservation: Sendable {
    let appAuditToken: Data
    let query: Data
    let response: Data
    let resolver: ResolverEndpoint
}
protocol DNSObservationSink: Sendable {
    /// Returns whether the observation was accepted. Must return promptly and honor task cancellation;
    /// the handler bounds the wait but cannot abandon a non-cooperative sink.
    func record(_ observation: DNSExchangeObservation) async -> Bool
}

struct DNSProxyStatisticsSnapshot: Equatable, Sendable {
    var received = 0, answered = 0, dropped = 0
    var formatErrors = 0, notImplemented = 0, refused = 0, serverFailures = 0
    var truncatedForClient = 0, overloaded = 0, malformedStreams = 0
    var observationsRecorded = 0, observationsFailed = 0, observationsSkipped = 0
    /// Queries answered locally because a deny rule blocks the name (counted apart from `answered`).
    var blocked = 0
}
final class DNSProxyStatistics: @unchecked Sendable {
    private let lock = NSLock()
    private var value = DNSProxyStatisticsSnapshot()
    func update(_ change: (inout DNSProxyStatisticsSnapshot) -> Void) {
        lock.lock()
        change(&value)
        lock.unlock()
    }
    var snapshot: DNSProxyStatisticsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

enum DNSChannel: Equatable, Sendable { case datagram, stream }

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
        let bytes = Array(query)
        guard bytes.count >= 12, bytes[4] == 0, bytes[5] == 1, let question = questionBytes(in: query) else { return nil }
        let queryFlags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        // QR, the client's opcode and RD, plus RA because this proxy recurses; rcode NOERROR.
        let flags: UInt16 = 0x8000 | (queryFlags & 0x7900) | 0x0080
        let address: [UInt8]? = type == 1 ? [UInt8](repeating: 0, count: 4) : type == 28 ? [UInt8](repeating: 0, count: 16) : nil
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

/// What `DNSQueryHandler.process` learned on the way, for the telemetry.
struct DNSQueryTrace {
    var name = "(unparsed)"
    var queryType = "?"
    var outcome = DNSLogOutcome.dropped
    var route: DNSRouteInfo?
    var endpoint: ResolverEndpoint?
    var usedSecondary = false
    var responseCode: Int?
    var answerSummary: String?
    var message: String?
    /// For `.blocked`: the rule and group the service named.
    var ruleID: String?
    var groupID: String?
}

/// Turns one client query into one reply. Every outcome is a deliberate DNS result:
/// malformed queries get FORMERR, unsupported ones NOTIMP/REFUSED, an unreachable upstream SERVFAIL,
/// and responses/garbage too short to answer are dropped.
struct DNSQueryHandler: Sendable {
    let upstream: any DNSUpstream
    let sink: (any DNSObservationSink)?
    let statistics: DNSProxyStatistics
    /// Receives one event per query for the DNS dashboard and log. nil = no telemetry.
    let telemetry: (any DNSTelemetryRecording)?
    var maximumUDPPayload = 1232
    var sinkTimeout: TimeInterval = 0.25
    /// Times the query for the telemetry and bounds the wait for the attribution sink.
    let clock: any WallClock
    /// Asked before a query is forwarded; a blocked name is answered locally. nil = no blocking.
    let blocker: DNSBlockGate?
    static let classicUDPPayload = 512

    init(
        upstream: any DNSUpstream, sink: (any DNSObservationSink)? = nil, statistics: DNSProxyStatistics = DNSProxyStatistics(), maximumUDPPayload: Int = 1232,
        sinkTimeout: TimeInterval = 0.25,
        telemetry: (any DNSTelemetryRecording)? = nil, blocker: DNSBlockGate? = nil, clock: any WallClock = SystemClock()
    ) {
        self.upstream = upstream
        self.sink = sink
        self.statistics = statistics
        self.maximumUDPPayload = maximumUDPPayload
        self.sinkTimeout = sinkTimeout
        self.telemetry = telemetry
        self.blocker = blocker
        self.clock = clock
    }

    func handle(_ query: Data, channel: DNSChannel, appAuditToken: Data?) async -> Data? {
        var trace = DNSQueryTrace()
        guard let telemetry else { return await process(query, channel: channel, appAuditToken: appAuditToken, trace: &trace) }
        telemetry.queryBegan()
        let started = clock.now()
        let startedUptime = clock.uptime()
        let reply = await process(query, channel: channel, appAuditToken: appAuditToken, trace: &trace)
        let elapsed = clock.uptime() - startedUptime
        telemetry.queryEnded(
            DNSQueryEvent(
                time: started, duration: elapsed, token: appAuditToken, name: trace.name, queryType: trace.queryType, channel: channel, outcome: trace.outcome,
                route: trace.route, endpoint: trace.endpoint, usedSecondary: trace.usedSecondary, responseCode: trace.responseCode,
                answerSummary: trace.answerSummary, message: trace.message, ruleID: trace.ruleID, groupID: trace.groupID))
        return reply
    }

    private func process(_ query: Data, channel: DNSChannel, appAuditToken: Data?, trace: inout DNSQueryTrace) async -> Data? {
        statistics.update { $0.received += 1 }
        let query = Data(query)
        guard query.count >= 12 else {
            statistics.update { $0.dropped += 1 }
            trace.outcome = .dropped
            trace.message = "shorter than a DNS header"
            return nil
        }
        let flags = UInt16(query[query.startIndex + 2]) << 8 | UInt16(query[query.startIndex + 3])
        guard flags & 0x8000 == 0 else {
            statistics.update { $0.dropped += 1 }
            trace.outcome = .dropped
            trace.message = "not a query"
            return nil
        }
        let message: DNSMessage
        do { message = try DNSWireParser.parse(query) } catch {
            trace.message = "unparsable query"
            return reply(query, .formatError, &trace, .formatError) { $0.formatErrors += 1 }
        }
        if let first = message.questions.first {
            trace.name = DNSDescribe.name(first.name)
            trace.queryType = DNSDescribe.typeName(first.type)
        }
        let edns = message.additionals.first(where: { $0.type == 41 }).map { Int($0.recordClass) }
        guard message.opcode == 0 else {
            trace.message = "opcode \(message.opcode)"
            return reply(query, .notImplemented, &trace, .notImplemented, edns) { $0.notImplemented += 1 }
        }
        guard message.questions.count == 1 else {
            trace.message = "\(message.questions.count) questions"
            return reply(query, .formatError, &trace, .formatError, edns) { $0.formatErrors += 1 }
        }
        let question = message.questions[0]
        guard ![UInt16(251), 252].contains(question.type) else {
            trace.message = "zone transfer refused"
            return reply(query, .refused, &trace, .refused, edns) { $0.refused += 1 }
        }
        guard (try? DNSValidation.query(query)) != nil else {
            trace.message = "invalid query"
            return reply(query, .formatError, &trace, .formatError, edns) { $0.formatErrors += 1 }
        }

        // Pi-hole style blocking: the service decides (and fails open), the proxy answers a blocked name itself and never asks a resolver.
        if let blocker, let token = appAuditToken, question.recordClass == 1, trace.name != "." {
            if let verdict = await blocker.verdict(name: trace.name, queryType: question.type, token: token) {
                if Task.isCancelled {
                    trace.outcome = .cancelled
                    trace.message = "cancelled"
                    return nil
                }
                if let blockedAnswer = DNSReplyBuilder.blockedReply(
                    to: query, type: question.type, ednsPayload: edns.map { max(Self.classicUDPPayload, min($0, maximumUDPPayload)) })
                {
                    statistics.update { $0.blocked += 1 }
                    trace.outcome = .blocked
                    trace.responseCode = 0
                    trace.ruleID = verdict.ruleID
                    trace.groupID = verdict.groupID
                    trace.answerSummary = question.type == 1 ? "A 0.0.0.0" : question.type == 28 ? "AAAA ::" : nil
                    trace.message = "blocked by rule \(verdict.ruleID)"
                    return blockedAnswer
                }
            }
        }

        let answer: DNSUpstreamAnswer
        do { answer = try await upstream.resolve(query) } catch {
            let (underlying, route) = DNSUpstreamFailure.unwrap(error)
            trace.route = route
            trace.endpoint = route?.primary
            if underlying is CancellationError || (underlying as? ResolverError) == .cancelled {
                trace.outcome = .cancelled
                trace.message = "cancelled"
                return nil
            }
            let failure = DNSDescribe.failure(underlying)
            trace.message = failure.message
            return reply(query, .serverFailure, &trace, failure.outcome, edns) { $0.serverFailures += 1 }
        }
        trace.route = answer.route
        trace.endpoint = answer.endpoint
        trace.usedSecondary = answer.usedSecondary
        if Task.isCancelled {
            trace.outcome = .cancelled
            trace.message = "cancelled"
            return nil
        }
        guard let upstreamMessage = try? DNSValidation.response(answer.response, for: query) else {
            trace.message = "invalid answer from the resolver"
            return reply(query, .serverFailure, &trace, .serverFailure, edns) { $0.serverFailures += 1 }
        }
        trace.responseCode = Int(upstreamMessage.responseCode)
        trace.answerSummary = DNSDescribe.answers(upstreamMessage)
        trace.message =
            DNSDescribe.rcodeName(upstreamMessage.responseCode)
            + (upstreamMessage.answers.isEmpty ? "" : ", \(upstreamMessage.answers.count) answer\(upstreamMessage.answers.count == 1 ? "" : "s")")

        let delivered = answer.response
        if channel == .datagram {
            let advertised = edns.map { max(Self.classicUDPPayload, min($0, maximumUDPPayload)) } ?? Self.classicUDPPayload
            if delivered.count > advertised {
                guard let truncated = DNSReplyBuilder.truncatedReply(to: query, response: delivered, ednsPayload: edns == nil ? nil : advertised) else {
                    trace.message = "answer too large and not truncatable"
                    return reply(query, .serverFailure, &trace, .serverFailure, edns) { $0.serverFailures += 1 }
                }
                // The full answer is observed when the client retries over TCP, not from this stub.
                statistics.update {
                    $0.truncatedForClient += 1
                    $0.answered += 1
                }
                trace.outcome = .truncated
                trace.message = "truncated, \(delivered.count) bytes (client limit \(advertised))"
                return truncated
            }
        }
        await observe(query: query, response: delivered, message: upstreamMessage, question: question, token: appAuditToken, endpoint: answer.endpoint)
        statistics.update { $0.answered += 1 }
        trace.outcome = .answered
        return delivered
    }

    private func reply(
        _ query: Data, _ code: DNSResponseCode, _ trace: inout DNSQueryTrace, _ outcome: DNSLogOutcome, _ edns: Int? = nil,
        count: (inout DNSProxyStatisticsSnapshot) -> Void
    ) -> Data? {
        statistics.update { count(&$0) }
        trace.outcome = outcome
        trace.responseCode = Int(code.rawValue)
        return DNSReplyBuilder.errorReply(to: query, code: code, ednsPayload: edns.map { max(Self.classicUDPPayload, min($0, maximumUDPPayload)) })
    }

    /// Attribution is best effort and never delays or alters the answer beyond `sinkTimeout`.
    /// When it fails nothing is recorded, so later flows simply stay without a verified name.
    private func observe(query: Data, response: Data, message: DNSMessage, question: DNSQuestion, token: Data?, endpoint: ResolverEndpoint) async {
        guard let sink, let token, question.recordClass == 1, [UInt16(1), 28].contains(question.type), [0, 3].contains(message.responseCode) else {
            statistics.update { $0.observationsSkipped += 1 }
            return
        }
        let observation = DNSExchangeObservation(appAuditToken: token, query: query, response: response, resolver: endpoint)
        let clock = self.clock
        let deadline = clock.uptime() + sinkTimeout
        let accepted = await withTaskGroup(of: Bool.self) { group -> Bool in
            group.addTask { await sink.record(observation) }
            group.addTask {
                try? await clock.sleep(untilUptime: deadline)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        statistics.update { if accepted { $0.observationsRecorded += 1 } else { $0.observationsFailed += 1 } }
    }
}

/// TCP DNS framing (RFC 1035 section 4.2.2): two-byte length prefixes over a byte stream that may
/// split or coalesce messages arbitrarily.
struct DNSStreamFrameBuffer {
    enum FrameError: Error, Equatable { case invalidLength }
    private var storage: [UInt8] = []
    mutating func append(_ data: Data) throws -> [Data] {
        storage.append(contentsOf: data)
        var frames: [Data] = []
        var offset = 0
        while storage.count - offset >= 2 {
            let length = Int(storage[offset]) << 8 | Int(storage[offset + 1])
            // A message shorter than a DNS header can never be valid; the stream cannot be resynchronised.
            guard length >= 12 else {
                storage.removeAll()
                throw FrameError.invalidLength
            }
            guard storage.count - offset - 2 >= length else { break }
            frames.append(Data(storage[(offset + 2)..<(offset + 2 + length)]))
            offset += 2 + length
        }
        storage.removeFirst(offset)
        return frames
    }
    var bufferedByteCount: Int { storage.count }
    static func encode(_ message: Data) -> Data? {
        guard message.count >= 12, message.count <= 65_535 else { return nil }
        return Data([UInt8(message.count >> 8), UInt8(message.count & 255)]) + message
    }
}

// MARK: DNS blocking gate

/// What the service said about one name.
struct DNSBlockVerdict: Equatable, Sendable {
    let ruleID: String
    let groupID: String?
}
enum DNSBlockCheckResult: Equatable, Sendable {
    case allowed
    case blocked(DNSBlockVerdict)
    /// The service did not answer (down, slow, refused, malformed): the name is resolved normally.
    case unavailable
}
protocol DNSBlockChecking: Sendable {
    /// One result per query, in order. May return fewer or throw nothing: missing entries count as `.unavailable`.
    func check(_ queries: [DNSBlockQuery]) async -> [DNSBlockCheckResult]
}

/// Asks the service whether a name is blocked, with a short deadline, a small cache and fail-open behaviour.
/// - Answers (blocked and allowed) are cached per application token and lowercase name for `cacheLifetime`, so a repeated lookup costs no
///   round trip and a policy change reaches the proxy within that time.
/// - Identical lookups in flight (A and AAAA of one name) share one request; a late answer after the deadline still fills the cache.
/// - A failure or timeout is never cached, and suspends checking for `retryAfterFailure` so a dead service costs one deadline, not one per query.
final class DNSBlockGate: @unchecked Sendable {
    private struct Key: Hashable {
        let token: Data
        let name: String
    }
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<DNSBlockCheckResult, Never>?
        init(_ continuation: CheckedContinuation<DNSBlockCheckResult, Never>) { self.continuation = continuation }
        func finish(_ value: DNSBlockCheckResult) {
            lock.lock()
            let current = continuation
            continuation = nil
            lock.unlock()
            current?.resume(returning: value)
        }
    }
    private let checker: any DNSBlockChecking
    let timeout: TimeInterval, cacheLifetime: TimeInterval, retryAfterFailure: TimeInterval
    private let cacheLimit: Int
    private let clock: any WallClock
    private let lock = NSLock()
    private var cache: [Key: (verdict: DNSBlockVerdict?, at: Date)] = [:]
    private var inflight: [Key: Task<DNSBlockCheckResult, Never>] = [:]
    private var suspendedUntil = Date.distantPast
    private(set) var requests = 0

    init(
        checker: any DNSBlockChecking, timeout: TimeInterval = 0.15, cacheLifetime: TimeInterval = 30, cacheLimit: Int = 4096,
        retryAfterFailure: TimeInterval = 1, clock: any WallClock = SystemClock()
    ) {
        self.checker = checker
        self.timeout = timeout
        self.cacheLifetime = cacheLifetime
        self.cacheLimit = cacheLimit
        self.retryAfterFailure = retryAfterFailure
        self.clock = clock
    }
    /// Number of requests sent to the checker (not served from the cache or an in-flight request).
    var requestCount: Int { lock.withLock { requests } }

    private enum Lookup { case cached(DNSBlockVerdict?), skip, pending(Task<DNSBlockCheckResult, Never>) }
    /// Cache hit, suspension or the (new or shared) request for `key`. Synchronous so the lock is never held across a suspension point.
    private func lookup(_ key: Key, queryType: UInt16, name: String) -> Lookup {
        lock.lock()
        defer { lock.unlock() }
        let now = clock.now()
        if let hit = cache[key], now.timeIntervalSince(hit.at) < cacheLifetime { return .cached(hit.verdict) }
        if now < suspendedUntil { return .skip }
        if let running = inflight[key] { return .pending(running) }
        requests += 1
        let task = Task { [checker] () -> DNSBlockCheckResult in
            let result = await checker.check([DNSBlockQuery(name: name, queryType: queryType, appAuditToken: key.token)]).first ?? .unavailable
            self.complete(key, result)
            return result
        }
        inflight[key] = task
        return .pending(task)
    }

    /// The blocking verdict for `name`, or nil to resolve it normally (allowed, unknown, or the service did not answer in time).
    func verdict(name: String, queryType: UInt16, token: Data) async -> DNSBlockVerdict? {
        let key = Key(token: token, name: name.lowercased())
        let task: Task<DNSBlockCheckResult, Never>
        switch lookup(key, queryType: queryType, name: name) {
        case .cached(let verdict): return verdict
        case .skip: return nil
        case .pending(let found): task = found
        }
        let result: DNSBlockCheckResult = await withCheckedContinuation { continuation in
            let once = Once(continuation)
            // The answer is delivered before the timer is cancelled, and a cancelled timer reports nothing, so a cancelled
            // timer can never replace a real answer with `.unavailable` (BUG-PLAT-01).
            let deadline = clock.uptime() + timeout
            let timer = Task { [clock] in
                guard (try? await clock.sleep(untilUptime: deadline)) != nil, !Task.isCancelled else { return }
                once.finish(.unavailable)
            }
            Task {
                let value = await task.value
                once.finish(value)
                timer.cancel()
            }
        }
        if case .blocked(let verdict) = result { return verdict }
        if result == .unavailable { lock.withLock { suspendedUntil = max(suspendedUntil, clock.now().addingTimeInterval(retryAfterFailure)) } }
        return nil
    }

    private func complete(_ key: Key, _ result: DNSBlockCheckResult) {
        lock.withLock {
            inflight.removeValue(forKey: key)
            let verdict: DNSBlockVerdict?
            switch result {
            case .unavailable: return
            case .allowed: verdict = nil
            case .blocked(let found): verdict = found
            }
            if cache.count >= cacheLimit {
                let now = clock.now()
                cache = cache.filter { now.timeIntervalSince($0.value.at) < cacheLifetime }
                if cache.count >= cacheLimit { cache.removeAll() }
            }
            cache[key] = (verdict, clock.now())
        }
    }
}
