import Foundation

/// The first byte of a journaled operation (OCP-MON-02): one table that both `encode` and `decode` read.
///
/// An event's tag is a base for its form plus the event kind (1 open, 2 data, 3 close). The plain forms are 16 (user 0) and 32
/// (a user ID follows the tag); an open event with a helper is 48 and 64, and an open event with connection detail is 80 and 96,
/// which also carries the helper; 112 and 128 are the same for a connection that was counted before. The other operations are
/// 1 (advance), 2 and 3 (rule match), and 4 and 5 (report state). Every number keeps its meaning, so earlier journals still
/// read, and an operation is written in the oldest form that can hold it.
struct JournalTag: Equatable, Sendable {
    enum Operation: Equatable, Sendable { case advance, ruleMatch, report, event(TrafficEvent.Kind) }
    /// What an open event carries after its outcome.
    enum Tail: Equatable, Sendable { case none, via, detail, countedDetail }

    let operation: Operation
    let hasUser: Bool
    let tail: Tail

    /// Every tag a journal may hold.
    static let all: [JournalTag] = {
        var tags = [JournalTag(operation: .advance, hasUser: false, tail: .none)]
        for hasUser in [false, true] {
            tags.append(JournalTag(operation: .ruleMatch, hasUser: hasUser, tail: .none))
            tags.append(JournalTag(operation: .report, hasUser: hasUser, tail: .none))
            for kind in [TrafficEvent.Kind.open, .data, .close] { tags.append(JournalTag(operation: .event(kind), hasUser: hasUser, tail: .none)) }
            tags.append(JournalTag(operation: .event(.open), hasUser: hasUser, tail: .via))
            tags.append(JournalTag(operation: .event(.open), hasUser: hasUser, tail: .detail))
            tags.append(JournalTag(operation: .event(.open), hasUser: hasUser, tail: .countedDetail))
        }
        return tags
    }()

    var byte: UInt8 {
        switch operation {
        case .advance: return 1
        case .ruleMatch: return hasUser ? 3 : 2
        case .report: return hasUser ? 5 : 4
        case .event(let kind):
            let base: UInt8
            switch tail {
            case .none: base = 16
            case .via: base = 48
            case .detail: base = 80
            case .countedDetail: base = 112
            }
            return base + (hasUser ? 16 : 0) + kind.rawValue
        }
    }

    init(operation: Operation, hasUser: Bool, tail: Tail) {
        self.operation = operation
        self.hasUser = hasUser
        self.tail = tail
    }

    /// The tag of a byte read from a journal; nil when no operation has that number.
    init?(byte: UInt8) {
        guard let tag = Self.all.first(where: { $0.byte == byte }) else { return nil }
        self = tag
    }

    /// The oldest form that holds `operation`.
    static func of(_ operation: HistoryOperation) -> JournalTag {
        switch operation {
        case .advance: return JournalTag(operation: .advance, hasUser: false, tail: .none)
        case .ruleMatch(_, _, let user): return JournalTag(operation: .ruleMatch, hasUser: user != 0, tail: .none)
        case .report(_, _, let user): return JournalTag(operation: .report, hasUser: user != 0, tail: .none)
        case .event(let e):
            let tail: Tail = e.kind != .open ? .none : e.detail != nil ? (e.wasCounted ? .countedDetail : .detail) : e.via != nil ? .via : .none
            return JournalTag(operation: .event(e.kind), hasUser: e.userID != 0, tail: tail)
        }
    }
}

extension HistoryOperation {
    /// Whether `decode` accepts what `encode` writes of it. The encoder knows no limit, the decoder does.
    var isReadable: Bool {
        switch self {
        case .advance: true
        case .ruleMatch(let rule, _, _): UserTrafficHistory.fits(rule)
        case .report(let id, _, _): UserTrafficHistory.fits(id)
        case .event(let event): UserTrafficHistory.fits(event)
        }
    }

    func encode(into w: inout ByteWriter) {
        let tag = JournalTag.of(self)
        w.u8(tag.byte)
        switch self {
        case .advance(let t): w.iv(t)
        case .ruleMatch(let r, let t, let u):
            // The rule match's user ID follows its fields, unlike the other forms.
            w.string(r)
            w.iv(t)
            if tag.hasUser { w.uv(UInt64(u)) }
        case .report(let id, let state, let u):
            if tag.hasUser { w.uv(UInt64(u)) }
            w.string(id)
            state.encode(into: &w)
        case .event(let e):
            if tag.hasUser { w.uv(UInt64(e.userID)) }
            w.iv(e.at)
            w.string(e.connectionID)
            switch e.kind {
            case .open:
                w.string(e.codeIdentity)
                w.optString(e.host)
                w.optString(e.domain)
                w.optString(e.remoteAddress)
                w.u16(e.remotePort)
                w.optString(e.ruleID)
                w.u8(e.outcome.rawValue)
                switch tag.tail {
                case .none: break
                case .via: w.string(e.via ?? "")
                case .detail, .countedDetail:
                    w.optString(e.via)
                    e.detail?.encode(into: &w)
                }
            case .data:
                w.uv(e.bytesIn)
                w.uv(e.bytesOut)
            case .close: break
            }
        }
    }

    static func decode(from r: inout ByteReader) throws -> HistoryOperation {
        guard let tag = JournalTag(byte: try r.u8()) else { throw TrafficStatsError.corrupt("operation tag") }
        switch tag.operation {
        case .advance: return .advance(to: try r.iv())
        case .ruleMatch:
            let s = try r.string()
            let t = try r.iv()
            guard tag.hasUser else { return .ruleMatch(ruleID: s, at: t) }
            let u = try r.uv()
            guard u <= UInt64(UInt32.max) else { throw TrafficStatsError.corrupt("user id") }
            return .ruleMatch(ruleID: s, at: t, userID: UInt32(u))
        case .report:
            let user = tag.hasUser ? try userID(from: &r) : 0
            let id = try r.string()
            return .report(connectionID: id, state: try ReportState.decode(from: &r), userID: user)
        case .event(let kind):
            let user = tag.hasUser ? try userID(from: &r) : 0
            let at = try r.iv()
            let id = try r.string()
            switch kind {
            case .open:
                let ident = try r.string()
                let host = try r.optString()
                let dom = try r.optString()
                let addr = try r.optString()
                let port = try r.u16()
                let rule = try r.optString()
                guard let o = Outcome(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("outcome") }
                var event = TrafficEvent.open(
                    at: at, connectionID: id, codeIdentity: ident, host: host, domain: dom, remoteAddress: addr, remotePort: port, ruleID: rule,
                    outcome: o, userID: user)
                switch tag.tail {
                case .none: break
                case .via: event.via = try r.string()
                case .detail, .countedDetail:
                    event.wasCounted = tag.tail == .countedDetail
                    event.via = try r.optString()
                    event.detail = try ConnectionDetail.decode(from: &r)
                }
                return .event(event)
            case .data:
                let i = try r.uv()
                return .event(.data(at: at, connectionID: id, bytesIn: i, bytesOut: try r.uv(), userID: user))
            case .close: return .event(.close(at: at, connectionID: id, userID: user))
            }
        }
    }

    /// The user ID that follows an event or report tag. User 0 has the shorter tag, so 0 here is damage.
    private static func userID(from r: inout ByteReader) throws -> UInt32 {
        let u = try r.uv()
        guard u <= UInt64(UInt32.max), u != 0 else { throw TrafficStatsError.corrupt("user id") }
        return UInt32(u)
    }
}
