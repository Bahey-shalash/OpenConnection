import Foundation

/// Whether two texts have the same bytes. `==` takes two spellings of an accented letter for one, and one must not be shown for the other.
private func sameBytes(_ first: String?, _ second: String?) -> Bool {
    switch (first, second) {
    case (nil, nil): true
    case (var first?, var second?):
        // Not `utf8.elementsEqual`, which goes byte by byte: this runs for every text of every row as a store is read.
        first.withUTF8 { one in
            second.withUTF8 { two in one.count == two.count && (one.count == 0 || memcmp(one.baseAddress!, two.baseAddress!, one.count) == 0) }
        }
    default: false
    }
}

/// What rows that came about the same way have in common: a program's repeated connections to one server differ in their times and
/// counters only. One object for all of them, so a row holds only what is its own. Never changed once made, so copies of the history
/// share it.
final class RowFacts: Sendable, Hashable {
    /// `ConnectionDetail` without the time the flow started, which is each row's own.
    struct Detail: Sendable {
        var processInstanceID: String
        var assertedHostname: String?
        var verifiedHostnames: [String]
        var transport: FlowTransport
        var direction: FlowDirection

        init(_ detail: ConnectionDetail) {
            processInstanceID = detail.processInstanceID
            assertedHostname = detail.assertedHostname
            verifiedHostnames = detail.verifiedHostnames
            transport = detail.transport
            direction = detail.direction
        }
    }

    let codeIdentity: String
    let host: String?, domain: String?, address: String?
    let port: UInt16
    let ruleID: String?
    let outcome: Outcome
    let processKey: UInt32, hostKey: UInt32, domainKey: UInt32, ruleKey: UInt32
    let via: String?
    let detail: Detail?

    init(
        codeIdentity: String, host: String?, domain: String?, address: String?, port: UInt16, ruleID: String?, outcome: Outcome, processKey: UInt32,
        hostKey: UInt32, domainKey: UInt32, ruleKey: UInt32, via: String?, detail: Detail?
    ) {
        self.codeIdentity = codeIdentity
        self.host = host
        self.domain = domain
        self.address = address
        self.port = port
        self.ruleID = ruleID
        self.outcome = outcome
        self.processKey = processKey
        self.hostKey = hostKey
        self.domainKey = domainKey
        self.ruleKey = ruleKey
        self.via = via
        self.detail = detail
    }

    func with(via: String?, detail: Detail?) -> RowFacts {
        RowFacts(
            codeIdentity: codeIdentity, host: host, domain: domain, address: address, port: port, ruleID: ruleID, outcome: outcome, processKey: processKey,
            hostKey: hostKey, domainKey: domainKey, ruleKey: ruleKey, via: via, detail: detail)
    }

    /// Every field counts; a new one belongs here.
    static func == (first: RowFacts, second: RowFacts) -> Bool {
        if first === second { return true }
        guard first.processKey == second.processKey, first.hostKey == second.hostKey, first.domainKey == second.domainKey,
            first.ruleKey == second.ruleKey, first.port == second.port, first.outcome == second.outcome,
            sameBytes(first.codeIdentity, second.codeIdentity), sameBytes(first.host, second.host), sameBytes(first.domain, second.domain),
            sameBytes(first.address, second.address), sameBytes(first.ruleID, second.ruleID), sameBytes(first.via, second.via)
        else { return false }
        switch (first.detail, second.detail) {
        case (nil, nil): return true
        case (let one?, let two?):
            return one.transport == two.transport && one.direction == two.direction && sameBytes(one.processInstanceID, two.processInstanceID)
                && sameBytes(one.assertedHostname, two.assertedHostname)
                && one.verifiedHostnames.elementsEqual(two.verifiedHostnames, by: { sameBytes($0, $1) })
        default: return false
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(processKey)
        hasher.combine(hostKey)
        hasher.combine(ruleKey)
        hasher.combine(address)
        hasher.combine(port)
        hasher.combine(outcome)
        hasher.combine(detail?.processInstanceID)
    }
}

/// Equal texts, name lists and row facts of one partition, so that each is in memory once. Only a way to share storage: nothing is read
/// from it, and what it holds is rebuilt from the history now and then (`shareValuesAnew`), so that what left the history leaves memory too.
struct SharedValues: Sendable {
    private var strings: Set<String> = []
    /// The list of one name, under the name: most rows have one verified name.
    private var nameLists: [String: [String]] = [:]
    private var facts: Set<RowFacts> = []
    /// Rows gone since this was built, whose values it may still hold.
    var rowsGone = 0

    /// `value`, in the storage of the equal text held already.
    mutating func string(_ value: String) -> String {
        // Up to 15 bytes are in the string itself, with nothing to share.
        guard value.utf8.count > 15 else { return value }
        let held = strings.insert(value).memberAfterInsert
        return sameBytes(held, value) ? held : value
    }
    mutating func string(_ value: String?) -> String? { value.map { string($0) } }

    mutating func names(_ value: [String]) -> [String] {
        guard value.count == 1 else { return value.map { string($0) } }
        let name = string(value[0])
        if let held = nameLists[name], sameBytes(held[0], name) { return held }
        let list = [name]
        nameLists[name] = list
        return list
    }

    mutating func detail(_ value: ConnectionDetail) -> ConnectionDetail {
        var value = value
        value.processInstanceID = string(value.processInstanceID)
        value.assertedHostname = string(value.assertedHostname)
        value.verifiedHostnames = names(value.verifiedHostnames)
        return value
    }

    mutating func row(_ value: RowFacts) -> RowFacts { facts.insert(value).memberAfterInsert }

    /// Takes in the texts of facts that are in the history already.
    mutating func keep(_ value: RowFacts) {
        guard facts.insert(value).inserted else { return }
        for text in [value.codeIdentity, value.host, value.domain, value.address, value.ruleID, value.via] { _ = string(text) }
        guard let detail = value.detail else { return }
        _ = string(detail.processInstanceID)
        _ = string(detail.assertedHostname)
        if let name = detail.verifiedHostnames.first, detail.verifiedHostnames.count == 1 {
            nameLists[string(name)] = detail.verifiedHostnames
        } else {
            for name in detail.verifiedHostnames { _ = string(name) }
        }
    }

    /// Lets go of a row's facts and their texts, except for `names`. Rows that hold an equal text keep theirs; only the next one brings its own.
    mutating func drop(_ value: RowFacts, keeping names: Set<String>) {
        facts.remove(value)
        var texts = [value.codeIdentity, value.host, value.domain, value.address, value.ruleID, value.via]
        texts += [value.detail?.processInstanceID, value.detail?.assertedHostname]
        for text in texts.compactMap({ $0 }) + (value.detail?.verifiedHostnames ?? []) where !names.contains(text) {
            strings.remove(text)
            nameLists.removeValue(forKey: text)
        }
    }
}

extension UserTrafficHistory.Conn {
    var codeIdentity: String { facts.codeIdentity }
    var host: String? { facts.host }
    var domain: String? { facts.domain }
    var address: String? { facts.address }
    var port: UInt16 { facts.port }
    var ruleID: String? { facts.ruleID }
    var outcome: Outcome { facts.outcome }
    var processKey: UInt32 { facts.processKey }
    var hostKey: UInt32 { facts.hostKey }
    var domainKey: UInt32 { facts.domainKey }
    var ruleKey: UInt32 { facts.ruleKey }
    /// Helper that opened the socket for `codeIdentity`; metadata only, not a counter key.
    var via: String? {
        get { facts.via }
        set { facts = facts.with(via: newValue, detail: facts.detail) }
    }
    /// The detail fields of the `history` reply; metadata only.
    var detail: ConnectionDetail? {
        get {
            facts.detail.map {
                ConnectionDetail(
                    processInstanceID: $0.processInstanceID, assertedHostname: $0.assertedHostname, verifiedHostnames: $0.verifiedHostnames,
                    transport: $0.transport, direction: $0.direction, startedAt: startedAt)
            }
        }
        set {
            startedAt = newValue?.startedAt ?? 0
            facts = facts.with(via: facts.via, detail: newValue.map(RowFacts.Detail.init))
        }
    }

    init(
        codeIdentity: String, host: String?, domain: String?, address: String?, port: UInt16, ruleID: String?, outcome: Outcome, processKey: UInt32,
        hostKey: UInt32, domainKey: UInt32, ruleKey: UInt32, firstSeen: Int64, lastSeen: Int64, closedAt: Int64, totals: Counters,
        ledger: CounterMap<Int64>, via: String? = nil, detail: ConnectionDetail? = nil
    ) {
        facts = RowFacts(
            codeIdentity: codeIdentity, host: host, domain: domain, address: address, port: port, ruleID: ruleID, outcome: outcome,
            processKey: processKey, hostKey: hostKey, domainKey: domainKey, ruleKey: ruleKey, via: via, detail: detail.map(RowFacts.Detail.init))
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
        self.closedAt = closedAt
        self.totals = totals
        self.ledger = ledger
        startedAt = detail?.startedAt ?? 0
    }
}

extension UserTrafficHistory {
    /// Rows gone before the shared values are worth rebuilding, whatever the number that stays.
    static let rowsGoneBeforeSharingAnew = 256

    /// Counts rows that expired or made room, and rebuilds the shared values once a quarter as many have gone as are held, so they keep
    /// no more than that of what left the history.
    mutating func noteRowsGone(_ count: Int) {
        shared.rowsGone += count
        if shared.rowsGone > max(Self.rowsGoneBeforeSharingAnew, connections.count / 4) { shareValuesAnew() }
    }

    /// Nothing of a hidden row stays in the shared values, except the names that others are counted under. Without building them anew: a rule
    /// can hide connections every second.
    mutating func stopSharing(_ hidden: Set<RowFacts>) {
        for facts in hidden {
            let named: [(CounterKind, String?)] = [
                (.process, facts.codeIdentity), (.host, facts.host), (.domain, facts.domain), (.rule, facts.ruleID)
            ]
            shared.drop(facts, keeping: Set(named.compactMap { kind, name in name.flatMap { lookup(kind, $0) == nil ? nil : $0 } }))
        }
    }

    /// Builds the shared values from what the history holds now. Nothing else is left in them afterwards.
    mutating func shareValuesAnew() {
        var anew = SharedValues()
        for table in interns { for name in table.names { _ = anew.string(name) } }
        for row in connections.values { anew.keep(row.facts) }
        for pair in destinations.entries.values { _ = anew.string(pair.address) }
        shared = anew
    }
}
