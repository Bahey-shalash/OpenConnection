import Foundation
import PolicyCore
import TrafficStats

/// What the recorder writes for a flow.
extension TrafficRecorder {
    /// The open event of a decided flow. Timestamps are the service clock at the decision, never a provider claim.
    static func openEvent(for event: DecisionEvent) -> TrafficEvent {
        let denied = event.decision.action != .allow
        return openEvent(
            flow: event.flow, ruleID: event.decision.ruleID, outcome: denied ? .denied : .allowed, at: event.at,
            refused: denied ? event.decision.policyEvidence?.deniedHostname : nil)
    }

    /// The open event of `flow` with the given verdict at `at`. `refused` is the site it was denied for when it carries no name.
    static func openEvent(flow: Flow, ruleID: String?, outcome: Outcome, at: Date, refused: String? = nil) -> TrafficEvent {
        // Verified DNS names, or the site a rule refused, so that a program that tries again and again is one blocked site and not a list
        // of numbers. An unverified assertion never becomes the host. Without a name, the address.
        let host = flow.verifiedHostnames?.sorted().first ?? refused ?? flow.remoteAddress
        // The responsible app stays the counter key; the helper that really opened the socket (when different) is metadata for "App via
        // helper" rows. The UID is the kernel-attested one the flow was admitted with, never a caller claim.
        let via = flow.helper.map(\.path).flatMap { $0 == flow.process.path ? nil : $0 }
        // Detail is metadata: a name too long for the store is left out rather than refusing the row.
        func fits(_ text: String) -> Bool { text.utf8.count <= 4_096 }
        let detail = ConnectionDetail(
            processInstanceID: flow.process.instanceID.flatMap { fits($0) ? $0 : nil } ?? "",
            assertedHostname: flow.assertedHostname.flatMap { fits($0) ? $0 : nil },
            verifiedHostnames: Array((flow.verifiedHostnames ?? []).filter(fits).prefix(ConnectionDetail.maxVerifiedHostnames)),
            transport: Self.transport(flow.transport), direction: flow.direction == .incoming ? .incoming : .outgoing,
            startedAt: Int64(flow.timestamp.timeIntervalSince1970))
        return .open(
            at: Int64(at.timeIntervalSince1970), connectionID: flow.id, codeIdentity: flow.process.path, host: host, remoteAddress: flow.remoteAddress,
            remotePort: flow.servicePort ?? 0, ruleID: ruleID, outcome: outcome, userID: flow.userID, via: via, detail: detail)
    }

    private static func transport(_ transport: Transport) -> FlowTransport {
        switch transport {
        case .tcp: .tcp
        case .udp: .udp
        case .icmp: .icmp
        case .other: .other
        }
    }

    /// The bytes of a connection without a row, one that began while the history was off or whose row was erased, for the totals alone.
    static func nameless(_ operation: HistoryOperation, refused: RejectReason?) -> HistoryOperation? {
        guard refused == .unknownConnection, case .event(let event) = operation, event.kind == .data, event.bytesIn > 0 || event.bytesOut > 0
        else { return nil }
        return .event(.nameless(.data, at: event.at, bytesIn: event.bytesIn, bytesOut: event.bytesOut, userID: event.userID))
    }
}
