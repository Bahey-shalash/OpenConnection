import Foundation

/// The transport of a connection, as the service resolved it.
public enum FlowTransport: UInt8, Sendable, Equatable { case other = 0, tcp = 1, udp = 2, icmp = 3 }

/// Which side opened a connection.
public enum FlowDirection: UInt8, Sendable, Equatable { case outgoing = 0, incoming = 1 }

/// What a row keeps about its connection beyond the counter keys: the facts the `history` reply lists (history-store-design.md,
/// section 2 A). Metadata only; no counter is keyed by it, and `hide` drops it with the row.
public struct ConnectionDetail: Sendable, Equatable {
    /// At most this many verified host names are kept per row.
    public static let maxVerifiedHostnames = 64

    public var processInstanceID: String
    public var assertedHostname: String?
    public var verifiedHostnames: [String]
    public var transport: FlowTransport
    public var direction: FlowDirection
    /// The service's own time of the flow's first admission, in Unix seconds.
    public var startedAt: Int64

    public init(
        processInstanceID: String, assertedHostname: String? = nil, verifiedHostnames: [String] = [], transport: FlowTransport = .tcp,
        direction: FlowDirection = .outgoing, startedAt: Int64
    ) {
        self.processInstanceID = processInstanceID
        self.assertedHostname = assertedHostname
        self.verifiedHostnames = verifiedHostnames
        self.transport = transport
        self.direction = direction
        self.startedAt = startedAt
    }

    /// Whether every string fits the decoder's bounds and the name list its cap.
    var isValid: Bool {
        UserTrafficHistory.fits(processInstanceID) && UserTrafficHistory.fits(assertedHostname)
            && verifiedHostnames.count <= Self.maxVerifiedHostnames && verifiedHostnames.allSatisfy { UserTrafficHistory.fits($0) }
            && startedAt >= 0 && startedAt <= UserTrafficHistory.maxTime
    }

    func encode(into w: inout ByteWriter) {
        w.string(processInstanceID)
        w.optString(assertedHostname)
        w.uv(UInt64(verifiedHostnames.count))
        for name in verifiedHostnames { w.string(name) }
        w.u8(transport.rawValue)
        w.u8(direction.rawValue)
        w.iv(startedAt)
    }

    static func decode(from r: inout ByteReader) throws -> ConnectionDetail {
        let instance = try r.string()
        let asserted = try r.optString()
        let count = try r.count()
        guard count <= maxVerifiedHostnames else { throw TrafficStatsError.corrupt("verified host names") }
        var names: [String] = []
        for _ in 0..<count { names.append(try r.string()) }
        guard let transport = FlowTransport(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("transport") }
        guard let direction = FlowDirection(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("direction") }
        let detail = ConnectionDetail(
            processInstanceID: instance, assertedHostname: asserted, verifiedHostnames: names, transport: transport, direction: direction,
            startedAt: try r.iv())
        guard detail.isValid else { throw TrafficStatsError.corrupt("connection detail") }
        return detail
    }
}

/// The filter's account of a connection: what it says it did, and its last accepted report (history-store-design.md, section 2 A).
public struct ReportState: Sendable, Equatable {
    /// The disposition the filter reported, which may differ from the service's decision.
    public var disposition: Outcome
    public var sequence: UInt64
    /// The service's time of the last accepted report, in Unix seconds.
    public var reportedAt: Int64

    public init(disposition: Outcome, sequence: UInt64, reportedAt: Int64) {
        self.disposition = disposition
        self.sequence = sequence
        self.reportedAt = reportedAt
    }

    func encode(into w: inout ByteWriter) {
        w.u8(disposition.rawValue)
        w.uv(sequence)
        w.iv(reportedAt)
    }

    static func decode(from r: inout ByteReader) throws -> ReportState {
        guard let disposition = Outcome(rawValue: try r.u8()) else { throw TrafficStatsError.corrupt("disposition") }
        let sequence = try r.uv()
        return ReportState(disposition: disposition, sequence: sequence, reportedAt: try r.iv())
    }
}
