import Foundation
import PolicyCore
import PolicyWire

public enum MonitorFilter: String, CaseIterable, Identifiable, Sendable {
    case all, allowed, denied, incoming, outgoing
    public var id: String { rawValue }
    var title: String {
        switch self {
        case .all: tr("All")
        case .allowed: tr("Allowed")
        case .denied: tr("Blocked")
        case .incoming: tr("Incoming")
        case .outgoing: tr("Outgoing")
        }
    }
}
public enum MonitorLevel: String, Sendable { case process, domain, host, address }
public enum MonitorOutcome: String, Sendable { case allowed, denied, unknown }

/// One connection as the monitor shows it, whichever source supplied it.
public struct MonitorConnection: Identifiable, Equatable, Sendable {
    public var id: String
    public var processPath: String
    public var host: String?
    public var domain: String?
    public var remoteAddress: String
    public var remotePort: UInt16?
    public var outcome: MonitorOutcome
    public var ruleID: String?
    public var direction: Direction?
    public var transport: String?
    public var firstSeen: Date
    public var lastSeen: Date
    public var sent: UInt64
    public var received: UInt64
    public var closed: Bool
    public var assertedHostname: String?
    /// Where the server is, when the service looked it up.
    public var location: TrafficLocation?
    /// Whose connection this is. Only present when the service sends other users' rows (administrator view).
    public var userID: UInt32?
    /// The helper that opened the connection for the app (`ssh` for an editor), when it is not the app itself.
    public var via: String?
    /// String work only: `URL(fileURLWithPath:)` asks the file system whether the path is a directory, and this runs for every
    /// connection on every poll (it kept the main thread busy with a day of history).
    public var processName: String { AppName.ofProcess(processPath) }
    public var displayHost: String { host ?? remoteAddress }
    /// The other side with the port: the server's port behind the address, or for an incoming connection the port of this Mac it came in on.
    public var place: String {
        let port = remotePort.map(String.init)
        // A site whose name was refused at the lookup has no port: nothing was connected.
        // An IPv6 address has colons of its own, so it goes in brackets before the port.
        guard direction == .incoming else { return port.map { (displayHost.contains(":") ? "[\(displayHost)]" : displayHost) + ":" + $0 } ?? displayHost }
        return port.map { tr("%@ on port %@", displayHost, $0) } ?? displayHost
    }
    public var viaName: String? { via.map(AppName.ofProcess) }
    /// A connection to an iCloud Private Relay ingress server: where it really goes is hidden from this Mac.
    public var throughPrivateRelay: Bool { (host ?? domain).map(PrivateRelay.isIngress) ?? false }

    public enum Direction: String, Sendable { case incoming, outgoing }

    public init(history record: ConnectionRecord) {
        let d = record.descriptor
        id = d.flowID
        processPath = d.executablePath
        host = d.verifiedHostnames.first
        domain = d.verifiedHostnames.first.flatMap { AlertRuleBuilder.registrableDomain($0) }
        remoteAddress = d.remoteAddress
        remotePort = d.remotePort
        outcome = MonitorOutcome(rawValue: d.historicalVerdict.rawValue) ?? .unknown
        ruleID = d.historicalRuleID
        direction = d.direction == .incoming ? .incoming : .outgoing
        transport = d.transport.rawValue
        firstSeen = d.startedAt
        lastSeen = record.latest?.observedAt ?? d.startedAt
        sent = record.latest?.cumulative.sent ?? 0
        received = record.latest?.cumulative.received ?? 0
        closed = record.latest?.closed ?? false
        assertedHostname = d.assertedHostname
    }
    public init(traffic row: TrafficConnectionRow) {
        id = row.connectionID
        processPath = row.process
        host = row.host
        domain = row.domain
        remoteAddress = row.remoteAddress ?? row.host ?? "unknown"
        remotePort = row.remotePort == 0 ? nil : row.remotePort
        outcome = MonitorOutcome(rawValue: row.outcome.rawValue) ?? .unknown
        ruleID = row.ruleID
        direction = row.direction.map { $0 == .incoming ? .incoming : .outgoing }
        // A blocked lookup was no connection yet, so it had none.
        transport = row.transport.flatMap { $0 == .other ? nil : $0.rawValue }
        firstSeen = Date(timeIntervalSince1970: TimeInterval(row.firstSeen))
        lastSeen = Date(timeIntervalSince1970: TimeInterval(row.lastSeen))
        sent = row.bytesOut
        received = row.bytesIn
        closed = row.closedAt != nil
        assertedHostname = row.reportedHost
        userID = row.userID
        location = row.location
        via = row.via.flatMap { $0 == row.process ? nil : $0 }
    }
    public init(
        id: String, processPath: String, host: String? = nil, remoteAddress: String, remotePort: UInt16? = 443, outcome: MonitorOutcome = .allowed,
        ruleID: String? = nil, direction: Direction? = .outgoing, firstSeen: Date, lastSeen: Date? = nil, sent: UInt64 = 0, received: UInt64 = 0,
        via: String? = nil
    ) {
        self.id = id
        self.processPath = processPath
        self.host = host
        domain = host.flatMap { AlertRuleBuilder.registrableDomain($0) }
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.outcome = outcome
        self.ruleID = ruleID
        self.direction = direction
        transport = "tcp"
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen ?? firstSeen
        self.sent = sent
        self.received = received
        closed = false
        assertedHostname = nil
        self.via = via
    }
}

/// iCloud Private Relay's ingress servers. Connections to them carry other traffic, so the map shows them as one docked pill.
public enum PrivateRelay {
    static let ingressSuffixes = [
        "mask.icloud.com", "mask-h2.icloud.com", "mask-api.icloud.com", "mask-canary.icloud.com", "mask.apple-dns.net", "mask-api.fe.apple-dns.net"
    ]
    public static func isIngress(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ingressSuffixes.contains { h == $0 || h.hasSuffix("." + $0) }
    }
}

/// The time window a row's activity strip covers: `count` buckets of `step` seconds from `start`.
public struct ActivityWindow: Equatable, Sendable {
    public var start: Date, step: TimeInterval, count: Int
    public init(start: Date, end: Date, count: Int = 12) {
        self.start = start
        self.count = count
        step = max(1, end.timeIntervalSince(start) / Double(count))
    }
}

public struct MonitorRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let level: MonitorLevel
    public let title: String
    public var subtitle: String?
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public var connections = 0
    public var allowed = 0
    public var denied = 0
    public var lastActivity: Date?
    public var flowIDs: [String] = []
    public var children: [MonitorRow]?
    /// Set on an "App via helper" row and the rows under it: rules made from them name the helper too.
    public var via: String?
    /// The path of the program every connection of this row is from: set on an app's row and on the rows under it. A rule made from the row
    /// takes it from here, since the connections may have left the list while its menu was open.
    var program: String?
    /// Set on an app row listed under a server: the row is about that app and that server, and so are rules made from it.
    var server: Server?
    struct Server: Equatable, Sendable {
        var level: MonitorLevel
        var title: String
    }
    /// The name the programs gave for the address this row stands for, when they all gave one and the same. Nothing confirms it.
    var reported: String?
    /// Bytes sent and received per bucket of the activity window, each connection spread evenly over the time it was open.
    public var activitySent: [UInt64] = []
    public var activityReceived: [UInt64] = []
    public var total: UInt64 { sent + received }
    /// Something was let through and no byte of it is counted (`DestinationRecord.isAmountUnknown`).
    var isAmountUnknown: Bool { total == 0 && allowed > 0 }
    /// What to search the rules for. No rule says "Editor via ssh", which is what such a row is called.
    var rulesSearch: String { level == .process ? program.map(AppName.ofProcess) ?? title : title }
}

extension MonitorRow {
    /// What VoiceOver says of the row after its name. `outcome` is nil when some of its connections were allowed and some blocked.
    func spokenFacts(outcome: Bool?, isOnMap: Bool, bits: Bool) -> String {
        var facts = [outcome == true ? tr("Allowed") : outcome == false ? tr("Blocked") : tr("Mixed outcomes")]
        if connections > 0 { facts.append(tr("%lld connections", count: connections)) }
        if total > 0 { facts.append(tr("Sent %@, received %@", ByteFormat.string(sent, bits: bits), ByteFormat.string(received, bits: bits))) }
        if isOnMap { facts.append(tr("Shown on the map")) }
        return facts.joined(separator: ", ")
    }
}

public struct ChartPoint: Identifiable, Equatable, Sendable {
    public let date: Date
    public let sent: UInt64
    public let received: UInt64
    public let denied: Int
    public var id: Date { date }
    public init(date: Date, sent: UInt64, received: UInt64, denied: Int = 0) {
        self.date = date
        self.sent = sent
        self.received = received
        self.denied = denied
    }
}
