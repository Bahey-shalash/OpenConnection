import Foundation

extension UserTrafficHistory {
    /// An event without a connection ID (`TrafficEvent.nameless`): it adds to the `all` key and its time bucket and to nothing else,
    /// so the meter and the daily totals go on while the recording switch is off (history-store-design.md, section 3). Only an open
    /// or data event with no name at all is valid.
    mutating func applyNameless(_ e: TrafficEvent) -> RejectReason? {
        let hasName = !e.codeIdentity.isEmpty || e.host != nil || e.domain != nil || e.remoteAddress != nil || e.ruleID != nil || e.via != nil
        guard e.kind != .close, !hasName, e.detail == nil, e.remotePort == 0, e.at >= 0, e.at <= Self.maxTime else { return .invalid }
        advance(to: e.at)
        guard let p = place(e.at) else { return .tooOld }
        var c = Counters(bytesIn: e.bytesIn, bytesOut: e.bytesOut)
        if e.kind == .open {
            c.connections = 1
            if e.outcome == .allowed { c.allowed = 1 } else if e.outcome == .denied { c.denied = 1 }
        }
        guard !c.isZero else { return nil }
        totals[Self.allKey, default: Counters()].add(c)
        bump(p, Self.allKey, c)
        return nil
    }
}
