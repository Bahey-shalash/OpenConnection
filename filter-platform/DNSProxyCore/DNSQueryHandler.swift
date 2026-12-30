import Clocks
import Foundation
import PolicyCore
import PolicyWire
import DNSResolver

enum DNSChannel: Equatable, Sendable { case datagram, stream }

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

    func handle(_ query: Data, channel: DNSChannel, appAuditToken: Data?, forLoginWindow: Bool = false) async -> Data? {
        var trace = DNSQueryTrace()
        guard let telemetry else {
            return await process(query, channel: channel, appAuditToken: appAuditToken, forLoginWindow: forLoginWindow, trace: &trace)
        }
        telemetry.queryBegan()
        let started = clock.now()
        let startedUptime = clock.uptime()
        let reply = await process(query, channel: channel, appAuditToken: appAuditToken, forLoginWindow: forLoginWindow, trace: &trace)
        let elapsed = clock.uptime() - startedUptime
        telemetry.queryEnded(
            DNSQueryEvent(
                time: started, duration: elapsed, token: appAuditToken, name: trace.name, queryType: trace.queryType, channel: channel, outcome: trace.outcome,
                route: trace.route, endpoint: trace.endpoint, usedSecondary: trace.usedSecondary, responseCode: trace.responseCode,
                answerSummary: trace.answerSummary, message: trace.message, ruleID: trace.ruleID, groupID: trace.groupID))
        return reply
    }

    private func process(
        _ query: Data, channel: DNSChannel, appAuditToken: Data?, forLoginWindow: Bool, trace: inout DNSQueryTrace
    ) async -> Data? {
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

        if DNSDetourNames.contains(trace.name),
            let empty = DNSReplyBuilder.emptyReply(to: query, ednsPayload: edns.map { max(Self.classicUDPPayload, min($0, maximumUDPPayload)) })
        {
            statistics.update { $0.answered += 1 }
            trace.outcome = .answered
            trace.responseCode = 0
            trace.message = "answered by the DNS proxy, so that lookups stay with it"
            return empty
        }
        if DNSDetourNames.mustNotLeave(trace.name) {
            trace.message = "answered by the DNS proxy: onion names belong to Tor, not to DNS"
            return reply(query, .nameError, &trace, .answered, edns) { $0.answered += 1 }
        }
        // Pi-hole style blocking: the service decides (and fails open), the proxy answers a blocked name itself and never asks a resolver.
        if let blocked = await blockedAnswer(to: query, question, token: appAuditToken, edns: edns, trace: &trace) { return blocked }
        if Task.isCancelled { return cancelled(&trace) }

        let answer: DNSUpstreamAnswer
        do { answer = try await upstream.resolve(query, forLoginWindow: forLoginWindow) } catch {
            let (underlying, route) = DNSUpstreamFailure.unwrap(error)
            trace.route = route
            trace.endpoint = route?.primary
            if underlying is CancellationError || (underlying as? ResolverError) == .cancelled { return cancelled(&trace) }
            let failure = DNSDescribe.failure(underlying)
            trace.message = failure.message
            return reply(query, .serverFailure, &trace, failure.outcome, edns) { $0.serverFailures += 1 }
        }
        trace.route = answer.route
        trace.endpoint = answer.endpoint
        trace.usedSecondary = answer.usedSecondary
        if Task.isCancelled { return cancelled(&trace) }
        guard let upstreamMessage = try? DNSValidation.response(answer.response, for: query) else {
            trace.message = "invalid answer from the resolver"
            return reply(query, .serverFailure, &trace, .serverFailure, edns) { $0.serverFailures += 1 }
        }
        // A tracker can hide behind a name of the site itself, which only the answer shows.
        let aliases = upstreamMessage.answers.compactMap { record in if case .cname(let name) = record.value { DNSDescribe.name(name) } else { nil } }
        if !aliases.isEmpty,
            let blocked = await blockedAnswer(to: query, question, aliases: aliases, token: appAuditToken, edns: edns, trace: &trace)
        {
            return blocked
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

    /// The proxy's own answer when the name is blocked, or, with `aliases`, a name it points to; nil when it is not.
    private func blockedAnswer(
        to query: Data, _ question: DNSQuestion, aliases: [String] = [], token: Data?, edns: Int?, trace: inout DNSQueryTrace
    ) async -> Data? {
        guard let blocker, let token, question.recordClass == 1, trace.name != ".",
            let verdict = await blocker.verdict(name: trace.name, aliases: aliases, queryType: question.type, token: token), !Task.isCancelled,
            let answer = DNSReplyBuilder.blockedReply(
                to: query, type: question.type, ednsPayload: edns.map { max(Self.classicUDPPayload, min($0, maximumUDPPayload)) })
        else { return nil }
        statistics.update { $0.blocked += 1 }
        trace.outcome = .blocked
        trace.responseCode = 0
        trace.ruleID = verdict.ruleID
        trace.groupID = verdict.groupID
        trace.answerSummary = question.type == 1 ? "A 0.0.0.0" : question.type == 28 ? "AAAA ::" : nil
        trace.message = "blocked by rule \(verdict.ruleID)" + (verdict.alias.map { ", because it points to \($0)" } ?? "")
        return answer
    }
    private func cancelled(_ trace: inout DNSQueryTrace) -> Data? {
        trace.outcome = .cancelled
        trace.message = "cancelled"
        return nil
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
