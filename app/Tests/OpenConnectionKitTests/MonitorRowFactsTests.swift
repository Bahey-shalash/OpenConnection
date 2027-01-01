import Foundation
import PolicyCore
import PolicyWire
import Testing
@testable import OpenConnectionKit

/// What the monitor's row inspector works out from a row and its connections: the program, addresses, ports, places and rules.
@Suite(.publicSuffixList)
@MainActor struct MonitorRowFactsTests {
    private func c(
        _ id: String, process: String = "/usr/bin/curl", host: String? = "a.example.com", address: String = "192.0.2.1", port: UInt16? = 443,
        rule: String? = nil
    ) -> MonitorConnection {
        MonitorFakes.connection(id, process: process, host: host, address: address, port: port, rule: rule)
    }
    private func row(level: MonitorLevel = .host, subtitle: String? = nil, via: String? = nil) -> MonitorRow {
        MonitorFakes.row(level: level, subtitle: subtitle, via: via)
    }

    @Test("the program is the one all connections share, else the process row's own")
    func programIsTheOneAllConnectionsShareElseTheProcessRowsOwn() {
        #expect(MonitorRowFacts(row: row(), records: [c("1"), c("2")]).processPath == "/usr/bin/curl")
        #expect(MonitorRowFacts(row: row(), records: [c("1"), c("2", process: "/bin/b")]).processPath == nil)
        #expect(MonitorRowFacts(row: row(level: .process, subtitle: "/Apps/A"), records: [c("1"), c("2", process: "/bin/b")]).processPath == "/Apps/A")
    }

    @Test("the signature is of the helper when the row has one")
    func signatureIsOfTheHelperWhenTheRowHasOne() {
        #expect(MonitorRowFacts(row: row(), records: [c("1")]).signedPath == "/usr/bin/curl")
        #expect(MonitorRowFacts(row: row(via: "/usr/bin/ssh"), records: [c("1")]).signedPath == "/usr/bin/ssh")
    }

    @Test("addresses and ports are sorted, distinct and cut off")
    func addressesAndPortsAreSortedDistinctAndCutOff() {
        let many = (1...8).map { c("\($0)", address: "192.0.2.\($0)", port: UInt16(1000 + $0)) } + [c("9", address: "192.0.2.1", port: nil)]
        let facts = MonitorRowFacts(row: row(), records: many)
        #expect(facts.addresses.count == 8)
        #expect(facts.addressText.hasSuffix("\n…"))
        #expect(facts.addressText.split(separator: "\n").count == 7, "six addresses and the mark")
        #expect(facts.ports.first == 1001)
        #expect(MonitorRowFacts(row: row(), records: [c("1")]).addressText == "192.0.2.1")
        let manyPorts = (1...14).map { c("\($0)", port: UInt16($0)) }
        #expect(MonitorRowFacts(row: row(), records: manyPorts).portText.split(separator: ",").count == 12)
        #expect(MonitorRowFacts(row: row(), records: manyPorts).portText.hasSuffix("12 …"), "the mark for the two left out")
        #expect(MonitorRowFacts(row: row(), records: Array(manyPorts.prefix(12))).portText.hasSuffix(", 12"))
    }

    @Test("only the first connections are listed and the rest point at the log")
    func onlyTheFirstConnectionsAreListedAndTheRestPointAtTheLog() {
        #expect(MonitorRowFacts(row: row(), records: (0..<60).map { c("\($0)") }).shown.count == 50)
    }

    @Test("a connection of today is listed with its time, and an older one with its day too")
    func anOlderConnectionNamesItsDay() {
        let now = Date()
        func line(daysAgo: Int) -> String {
            var connection = c("1")
            connection.lastSeen = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now)!
            return MonitorRowFacts.detailLine(connection)
        }
        #expect(line(daysAgo: 0).hasSuffix(" · " + now.formatted(date: .omitted, time: .shortened)))
        #expect(Set((0...2).map(line(daysAgo:))).count == 3, "the same time on three days")
    }

    @Test("places are busiest first, then by name")
    func placesAreBusiestFirstThenByName() {
        var berlin = c("1")
        berlin.location = TrafficLocation(kind: .located, countryCode: "DE", city: "Berlin", latitude: 52, longitude: 13)
        var paris = c("2")
        paris.location = TrafficLocation(kind: .located, countryCode: "FR", city: "Paris", latitude: 48, longitude: 2)
        var rome = c("3")
        rome.location = TrafficLocation(kind: .located, countryCode: "IT", city: "Rome", latitude: 41, longitude: 12)
        let facts = MonitorRowFacts(row: row(), records: [paris, rome, rome, berlin, c("4")])
        #expect(facts.places.map(\.count) == [2, 1, 1])
        #expect(facts.places.first?.name == GeoMapModel.caption(for: rome.location))
        #expect(facts.places[1].name == GeoMapModel.caption(for: berlin.location), "ties by name")
    }

    @Test("the rules are the deciding ones and those written for the program, then the missing")
    func rulesAreTheDecidingOnesAndThoseWrittenForTheProgramThenTheMissing() {
        var byPath = Rule(id: "path", action: .allow)
        byPath.process = IdentityPattern(path: "/usr/bin/curl")
        var withHelper = Rule(id: "helper", action: .deny)
        withHelper.process = IdentityPattern(path: "/usr/bin/curl")
        withHelper.helper = IdentityPattern(path: "/usr/bin/other")
        let deciding = Rule(id: "decider", action: .deny)
        let unrelated = Rule(id: "unrelated", action: .deny)
        let records = [c("1", rule: "decider"), c("2", rule: "gone")]
        let plain = MonitorRowFacts(row: row(), records: records).rules(from: [byPath, withHelper, deciding, unrelated])
        #expect(plain.rules.map(\.id) == ["path", "helper", "decider"])
        #expect(plain.missing == ["gone"])
        let via = MonitorRowFacts(row: row(via: "/usr/bin/ssh"), records: records).rules(from: [byPath, withHelper, deciding])
        #expect(via.rules.map(\.id) == ["path", "decider"], "a helper rule for another helper is not this row's")
    }

    @Test("a rule that names the app by its signature is one of the app's rules")
    func aRuleThatNamesTheAppByItsSignatureIsListed() {
        let signature = CodeSignatureInfo(identifier: "com.example.app", teamIdentifier: "TEAM123456")
        var mine = Rule(id: "mine", action: .deny, destination: Destination(.host, "example.org"))
        mine.process = IdentityPattern(codeIdentifier: "com.example.app", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
        var another = mine
        another.id = "another"
        another.process = IdentityPattern(codeIdentifier: "com.example.other", teamIdentifier: "TEAM123456", requireTrustedSignature: true)
        let facts = MonitorRowFacts(row: row(), records: [c("1")])
        #expect(facts.rules(from: [mine, another], signatures: ["/usr/bin/curl": signature]).rules.map(\.id) == ["mine"])
        #expect(facts.rules(from: [mine, another]).rules.isEmpty, "an app whose signature is not read is not named by one")
        let unchecked = ["/usr/bin/curl": SeenProgram.seen("/usr/bin/curl", as: nil)]
        #expect(facts.rules(from: [mine], signatures: ["/usr/bin/curl": signature], seen: unchecked).rules.isEmpty, "the filter matches it by none")
    }

    @Test("a rule for the row's helper is listed, by path or by signature, and one for another helper is not")
    func aRuleThatNamesTheHelperByItsSignatureIsListed() {
        let ssh = CodeSignatureInfo(identifier: "com.example.ssh", teamIdentifier: "TEAM123456")
        func rule(_ id: String, _ helper: IdentityPattern) -> Rule {
            var rule = Rule(id: id, action: .deny)
            (rule.process, rule.helper) = (IdentityPattern(path: "/usr/bin/curl"), helper)
            return rule
        }
        let rules: RuleList = [
            rule("path", IdentityPattern(path: "/opt/ssh")),
            rule("signed", IdentityPattern(codeIdentifier: "com.example.ssh", teamIdentifier: "TEAM123456", requireTrustedSignature: true)),
            rule("other", IdentityPattern(codeIdentifier: "com.example.scp", teamIdentifier: "TEAM123456", requireTrustedSignature: true))
        ]
        let facts = MonitorRowFacts(row: row(via: "/opt/ssh"), records: [c("1")])
        #expect(facts.rules(from: rules, signatures: ["/opt/ssh": ssh]).rules.map(\.id) == ["path", "signed"])
        #expect(facts.rules(from: rules, seen: ["/opt/ssh": .seen("/opt/ssh", as: ssh)]).rules.map(\.id) == ["path", "signed"])
    }
}
