import Foundation
import PolicyCore

/// What the engine is asked about a verdict: the connections behind the click, and one of every kind that a rule saying otherwise is about.
extension TemporaryVerdictRanking {
    /// A connection that a verdict claims, as the engine is asked about it.
    struct Probe {
        var path: String
        var via: String?
        var host: String?
        /// Reserved for documentation (RFC 5737).
        var address = "192.0.2.1"
        var direction = Direction.outgoing
        var transport = Transport.tcp
        var protocolNumber: UInt32?
        /// The server's port; for an incoming connection the one of this Mac.
        var port: UInt16?
        var user = getuid()
        /// The programs of it that are asked about without their signature, which the filter may not be able to check.
        var bare: Set<String> = []
        var isBare: Bool { !bare.isEmpty }
        /// Asked about the same program in another folder.
        var isMoved = false
        var moved: Probe {
            var probe = self
            probe.isMoved = true
            return probe
        }
    }

    /// The probes, and of the rules in force those that match one of them. So neither thousands of places nor thousands of rules about other
    /// things make a click slow. Their lifetimes are left out, which name a session or a run of the program that is not known here.
    /// `aiming` leaves out what the verdict is not ranked over, `lists` says whether the entries of the lists can answer.
    func question(about verdict: Rule, _ connections: [MonitorConnection], aiming: Bool, lists asksLists: Bool, without replaced: Set<String> = [])
        -> (probes: [Probe], rules: [Rule], isWhole: Bool)
    {
        let paths = verdict.process.map { [path(of: $0)] } ?? Set(connections.map(\.processPath)).sorted()
        let programs = paths.map(identity)
        let individual = rules.individual
        var others = individual.filter { old in
            old.presentation == nil && old.bpfTarget != true && old.enabled != false && old.lifetime?.hasExpired(at: now) != true
                && (asksLists || old.groupID.map(lists.contains) != true) && (replaced.isEmpty || !replaced.contains(old.id))
                // With no program clicked and no connection at hand, a rule of any program can be about it.
                && (old.process.map { pattern in programs.isEmpty || programs.contains { Self.couldName(pattern, $0) } } ?? true)
        }
        let claimed = claim(verdict, connections, paths, others, aiming: aiming)
        if rules.count > individual.count { others += packed(at: claimed.probes, asksLists: asksLists) }
        let asked = narrowed(claimed.probes + unsigned(claimed.probes, verdict), others, about: verdict, byName: asksLists)
        return (asked.probes, asked.rules, claimed.isWhole)
    }
    /// The filter passes a signature on only where it can check the running program, which an update in place puts an end to. A block has to hold
    /// then too. An allow does for a program that was seen like that, or that it names by path; else the person is asked again.
    private func unsigned(_ probes: [Probe], _ verdict: Rule) -> [Probe] {
        func isUncertain(_ path: String, _ name: IdentityPattern?) -> Bool {
            let (identity, subject) = (identity(path), subject(path))
            guard identity.codeIdentifier != nil || identity.teamIdentifier != nil else { return false }
            return verdict.action == .deny || !subject.isSettled && (subject.seen != nil || name?.teamIdentifier == nil)
        }
        return probes.compactMap { probe in
            var probe = probe
            if isUncertain(probe.path, verdict.process) { probe.bare.insert(probe.path) }
            if let via = probe.via, isUncertain(via, verdict.helper) { probe.bare.insert(via) }
            return probe.isBare ? probe : nil
        }
    }
    /// The entries of long lists at the places asked, from their tables: going through the lists would take far longer than a click may.
    private func packed(at probes: [Probe], asksLists: Bool) -> [Rule] {
        var names: Set<String> = []
        var addresses: Set<String> = []
        var entries: [Rule] = []
        for probe in probes {
            if let host = probe.host, names.insert(host).inserted { entries += rules.packedEntries(naming: host, at: nil) }
            if addresses.insert(probe.address).inserted { entries += rules.packedEntries(naming: nil, at: probe.address) }
        }
        var seen: Set<String> = []
        return entries.filter { (asksLists || $0.groupID.map(lists.contains) != true) && seen.insert($0.id).inserted }
    }

    /// The connections of the row, and what is inside the click for every rule that says otherwise. `isWhole`: none of it was left out of the aim.
    private func claim(_ verdict: Rule, _ connections: [MonitorConnection], _ paths: [String], _ others: [Rule], aiming: Bool)
        -> (probes: [Probe], isWhole: Bool)
    {
        let users = connections.isEmpty ? [getuid()] : Set(connections.map { $0.userID ?? getuid() }).sorted()
        let row = connections.compactMap { probe(of: $0, under: verdict) }
        // A place with no connection at hand, and what has a place nobody has seen yet: a whole program, everything under a domain.
        var probes: [Probe] = []
        if row.isEmpty || verdict.destination == nil || verdict.destination?.kind == .domain {
            probes = paths.flatMap { path in users.map { place(of: verdict, from: path, user: $0) } }
        }
        // All of a program is also what comes in to it.
        if verdict.destination == nil, verdict.direction == nil, verdict.helper == nil {
            probes += probes.map { probe in
                var probe = probe
                (probe.direction, probe.host) = (.incoming, nil)
                return probe
            }
        }
        // Allowing a whole program lifts no list, so what a list names is asked only where the row has been there.
        let contrary = others.filter {
            $0.action != verdict.action && $0.action != .ask && (verdict.destination != nil || $0.groupID.map(lists.contains) != true)
        }
        // A rule for good about a domain leaves a narrower one about a name inside it as the exception it was.
        let keepsNames = aiming && verdict.action == .allow && verdict.lifetime == nil && verdict.destination?.kind == .domain
        for other in contrary where !(keepsNames && isInside(other.destination, verdict.destination)) {
            probes += scoped(other, under: verdict, paths, users)
        }
        if keepsNames { return (probes, false) }
        // No rank helps against what the rule cannot match at all, so it is not aimed at, and counts as not held.
        let aimed = aiming ? row.filter { canMatch(verdict, $0) } : row
        return (probes + aimed, aimed.count == row.count)
    }
    private func isInside(_ destination: Destination?, _ domain: Destination?) -> Bool {
        guard destination?.kind == .host || destination?.kind == .domain, let outer = domain?.value.map(Self.normalized) else { return false }
        return destination?.allValues.map(Self.normalized).allSatisfy { $0 != outer && $0.hasSuffix("." + outer) } == true
    }

    /// Nil for a connection that the click does not reach: another helper's on a row "App via helper", and an incoming one of an action that is
    /// only about what goes out.
    private func probe(of c: MonitorConnection, under verdict: Rule) -> Probe? {
        guard !c.remoteAddress.isEmpty, verdict.helper == nil || AppSubject.isSame(c.via, verdict.helper.map { path(of: $0) }),
            verdict.direction == nil || verdict.direction == (c.direction == .incoming ? .incoming : .outgoing)
        else { return nil }
        let isAddress = IPAddressSyntax.isValid(c.remoteAddress)
        var probe = Probe(path: c.processPath, via: c.via, host: c.host ?? (isAddress || c.remoteAddress == "unknown" ? nil : c.remoteAddress))
        if isAddress { probe.address = c.remoteAddress }
        probe.direction = c.direction == .incoming ? .incoming : .outgoing
        probe.transport = c.transport.flatMap { Transport(rawValue: $0.lowercased()) } ?? .tcp
        (probe.port, probe.user) = (c.remotePort, c.userID ?? getuid())
        return probe
    }
    /// Whether the verdict's place can match the connection. A name is never matched by what comes in.
    private func canMatch(_ verdict: Rule, _ probe: Probe) -> Bool {
        guard let destination = verdict.destination else { return true }
        if destination.kind == .host || destination.kind == .domain, probe.direction == .incoming { return false }
        return Self.covers(destination, probe.host.map(Self.normalized), probe.address)
    }

    /// A connection to the place clicked, about which nothing else is known.
    private func place(of verdict: Rule, from path: String, user: UInt32) -> Probe {
        var probe = Probe(path: path, via: verdict.helper.map { self.path(of: $0) }, user: user)
        probe.direction = verdict.direction ?? .outgoing
        let value = verdict.destination?.value ?? ""
        switch verdict.destination?.kind {
        case .host?: probe.host = value
        case .domain?: probe.host = "a-new-place." + value  // `.invalid` never resolves (RFC 2606).
        case .ip?: probe.address = value
        default: probe.host = "a-new-place.invalid"
        }
        return probe
    }

    /// The connections that are inside the click and inside `other`: its ports, protocol, direction, helper and places.
    private func scoped(_ other: Rule, under verdict: Rule, _ paths: [String], _ users: [UInt32]) -> [Probe] {
        guard other.userID.map(users.contains) != false, verdict.direction == nil || other.direction == nil || verdict.direction == other.direction
        else { return [] }
        let own = verdict.helper.map { path(of: $0) }
        if let theirs = other.helper, let own, !Self.couldName(theirs, identity(own)) { return [] }
        let via = own ?? other.helper.map { path(of: $0) }
        var programs = paths
        if verdict.process == nil { programs = other.process.map { [path(of: $0)] } ?? (paths.isEmpty ? ["/a-new-program"] : paths) }
        // A rule for both directions is asked in both.
        let directions = (other.direction ?? verdict.direction).map { [$0] } ?? [.outgoing, .incoming]
        let ports: [UInt16?] = other.ports?.map(\.lower) ?? [nil]
        var found: [Probe] = []
        for direction in directions {
            for place in places(of: other.destination, inside: verdict.destination, direction) {
                for (program, port) in programs.flatMap({ program in ports.map { (program, $0) } }) {
                    var probe = Probe(path: program, via: via, host: place.host, address: place.address, user: other.userID ?? users[0])
                    (probe.direction, probe.port, probe.protocolNumber) = (direction, port, other.protocolNumber)
                    probe.transport = other.transport ?? Self.transport(of: other.protocolNumber)
                    found.append(probe)
                }
            }
        }
        return found
    }
    /// Points of each place of `theirs` that lie inside the click. Where they share none, any point of the click does: the engine says which
    /// rules match it.
    private func places(of theirs: Destination?, inside clicked: Destination?, _ direction: Direction) -> [(host: String?, address: String)] {
        let named = clicked?.kind == .host || clicked?.kind == .domain
        // What was clicked by name is reached by no incoming connection.
        if named, direction == .incoming { return [] }
        let isName = theirs?.kind == .host || theirs?.kind == .domain
        return points(of: theirs).map { value in
            var host = direction == .incoming ? nil : isName ? value : nil
            var address = "192.0.2.1"
            switch theirs?.kind {
            case .ip?, .cidr?: address = String(value.prefix { $0 != "/" })
            case .localNetwork?: address = value
            case .multicast?, .bonjour?: address = "224.0.0.251"
            case .broadcast?: address = "255.255.255.255"
            default: if !isName, direction == .outgoing { host = "a-new-place.invalid" }
            }
            let wanted = clicked?.value ?? ""
            switch clicked?.kind {
            case .host?: host = wanted
            case .domain?:
                let inside = host.map(Self.normalized).map { $0 == Self.normalized(wanted) || $0.hasSuffix("." + Self.normalized(wanted)) } == true
                if !inside { host = "a-new-place." + wanted }
            case .ip?:
                address = wanted
                if host == "a-new-place.invalid" { host = nil }
            default: break
            }
            return (host, address)
        }
    }
    /// A rule about one name or address of a place must not stand for the rest of it, so a domain and the local network are asked twice.
    private func points(of place: Destination?) -> [String] {
        let values = place?.allValues.isEmpty == false ? place?.allValues ?? [] : [""]
        switch place?.kind {
        case .domain?: return values.flatMap { [$0, "a-new-place." + $0] }
        case .localNetwork?: return ["192.168.1.1", "192.168.77.77"]
        default: return values
        }
    }
    private static func transport(of number: UInt32?) -> Transport {
        switch number {
        case nil, 6: .tcp
        case 17: .udp
        case 1: .icmp
        default: .other
        }
    }

    // MARK: programs

    /// The path of the program a pattern names. For a signature alone that of the one clicked that has it, else one made up.
    func path(of pattern: IdentityPattern) -> String {
        if let path = pattern.path ?? programs.first(where: { Self.couldName(pattern, identity($0)) }) { return path }
        let made = "/signed/\(pattern.teamIdentifier ?? "-")/\(pattern.codeIdentifier ?? "-")"
        var identity = identity(made)
        (identity.codeIdentifier, identity.teamIdentifier) = (pattern.codeIdentifier, pattern.teamIdentifier)
        work.identities[made] = identity
        return made
    }
    /// False only for a pattern that the engine cannot match to this program.
    static func couldName(_ pattern: IdentityPattern?, _ program: ProcessIdentity) -> Bool {
        guard let pattern else { return true }
        return (pattern.path.map { $0 == pattern.identifyingProperty || AppSubject.isSame($0, program.path) } ?? true)
            && (pattern.codeIdentifier == nil || pattern.codeIdentifier == program.codeIdentifier)
            && (pattern.teamIdentifier == nil || pattern.teamIdentifier == program.teamIdentifier)
    }
    /// The program as the engine saw it. A monitor's row carries no signature, so it is read here.
    func identity(_ path: String) -> ProcessIdentity {
        if let known = work.identities[path] { return known }
        let subject = subject(path)
        var identity = subject.process
        if subject.seen != nil {
            work.identities[path] = identity
            return identity
        }
        // A program that cannot be read now is the one the rules that name its path say it is.
        if identity.codeIdentifier == nil || identity.teamIdentifier == nil {
            let own = rules.individual.flatMap { [$0.process, $0.helper] }.compactMap { $0 }.filter { AppSubject.isSame($0.path, path) }
            identity.codeIdentifier = identity.codeIdentifier ?? own.lazy.compactMap(\.codeIdentifier).first
            identity.teamIdentifier = identity.teamIdentifier ?? own.lazy.compactMap(\.teamIdentifier).first
        }
        identity.signatureTrusted = true
        work.identities[path] = identity
        return identity
    }
    func subject(_ path: String) -> AppSubject {
        if let known = work.subjects[path] { return known }
        let subject = readSubject(path)
        work.subjects[path] = subject
        return subject
    }
}
