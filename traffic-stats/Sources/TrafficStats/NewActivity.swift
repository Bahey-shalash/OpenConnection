import Foundation

/// A server a program had not talked to before: a site (the registrable domain, so another host of a known site is not new) or, for a
/// connection without a name, an address.
public struct NewServer: Equatable, Sendable {
    public var name: String
    public var firstSeen: Int64
    /// How many hosts of the site the program reached.
    public var hosts: Int
    public var counters: Counters
    /// Whether no other program of these users had talked to it before either.
    public var newToUser: Bool
}

/// What one program did for the first time in a span of time.
public struct ProgramActivity: Equatable, Sendable {
    /// How the new servers compare with the program's own past. A comparison of numbers, and no judgement on the program.
    public enum Kind: String, Sendable, CaseIterable {
        /// A program that seldom talks to new servers did.
        case notable
        /// The program itself connected for the first time.
        case newProgram
        /// It has been here for less than three days, so there is nothing to compare with.
        case learning
        /// New servers are usual for it, as for a browser.
        case routine
    }
    public var program: String
    public var firstSeen: Int64
    public var kind: Kind
    /// New servers a day over the four weeks before, without the program's first day.
    public var usualPerDay: Double
    /// Newest first.
    public var servers: [NewServer]
}

extension TrafficHistory {
    static let day: Int64 = 86_400
    private static let learningDays: Int64 = 3
    private static let baselineDays: Int64 = 28

    /// What the programs of `scope` did for the first time since `since`, worked out from the destination table when it is asked for. A program
    /// that several users run is one program with one past.
    /// - Parameters:
    ///   - isLocal: hosts and addresses of the local network, which change with every network and are left out.
    ///   - suffixes: nil compares whole host names.
    public func newActivity(
        scope: UserScope, since: Int64, program only: String? = nil, suffixes: PublicSuffixList?, isLocal: (String) -> Bool
    ) -> (historyStart: Int64?, programs: [ProgramActivity]) {
        let pairs = destinations(limit: Int.max, scope: scope)
        var sites: [String: String?] = [:]
        func site(_ host: String) -> String? {
            if let known = sites[host] { return known }
            let site = isLocal(host) ? nil : suffixes?.registrableDomain(of: host) ?? host
            sites[host] = .some(site)
            return site
        }
        var programs: [String: [String: NewServer]] = [:]
        var firstUse: [String: Int64] = [:]
        var reached: [String: Set<String>] = [:]
        for pair in pairs {
            guard let name = site(pair.host) else { continue }
            let counters = Counters(
                bytesIn: pair.bytesIn, bytesOut: pair.bytesOut, connections: pair.connections, allowed: pair.allowed, denied: pair.denied)
            var server = programs[pair.codeIdentity]?[name] ?? NewServer(name: name, firstSeen: pair.firstSeen, hosts: 0, counters: Counters(), newToUser: true)
            server.firstSeen = min(server.firstSeen, pair.firstSeen)
            // Two users can have reached the same host with it.
            if reached[pair.codeIdentity, default: []].insert(pair.host).inserted { server.hosts += 1 }
            server.counters.add(counters)
            programs[pair.codeIdentity, default: [:]][name] = server
            firstUse[name] = min(firstUse[name] ?? pair.firstSeen, pair.firstSeen)
        }
        let found = programs.compactMap { program, servers -> ProgramActivity? in
            guard only == nil || only == program else { return nil }
            return Self.activity(of: program, Array(servers.values), since: since, until: now, firstUse: firstUse)
        }
        return (pairs.map(\.firstSeen).min(), found.sorted(by: Self.precedes))
    }

    private static func activity(of program: String, _ servers: [NewServer], since: Int64, until: Int64, firstUse: [String: Int64]) -> ProgramActivity? {
        guard let start = servers.map(\.firstSeen).min() else { return nil }
        var new = servers.filter { $0.firstSeen >= since }
        guard !new.isEmpty else { return nil }
        for index in new.indices { new[index].newToUser = firstUse[new[index].name].map { $0 >= since } ?? true }
        new.sort { ($1.firstSeen, $0.name) < ($0.firstSeen, $1.name) }
        // The first day is the program's settling in and says nothing about its habits.
        let from = max(start + day, since - baselineDays * day)
        let days = Double(max(since - from, 0)) / Double(day)
        let usual = days > 0 ? Double(servers.count { $0.firstSeen >= from && $0.firstSeen < since }) / days : 0
        let span = max(Double(until - since) / Double(day), 1)
        let kind: ProgramActivity.Kind =
            if start >= since { .newProgram } else if since - start < learningDays * day {
                .learning
            } else if usual >= 1,
                Double(new.count) <= 3 * usual * span
            { .routine } else { .notable }
        return ProgramActivity(program: program, firstSeen: start, kind: kind, usualPerDay: usual, servers: new)
    }

    /// Notable programs first, routine ones last, the newest first within a kind.
    private static func precedes(_ a: ProgramActivity, _ b: ProgramActivity) -> Bool {
        let order = ProgramActivity.Kind.allCases
        let (x, y) = (order.firstIndex(of: a.kind) ?? 0, order.firstIndex(of: b.kind) ?? 0)
        if x != y { return x < y }
        let (newestA, newestB) = (a.servers.first?.firstSeen ?? 0, b.servers.first?.firstSeen ?? 0)
        return newestA != newestB ? newestA > newestB : a.program < b.program
    }
}
