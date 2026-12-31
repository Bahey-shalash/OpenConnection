import FileSystemPort
import Foundation
import PolicyCore
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// The last good copy on disk: what a 304 does with a good, a missing and a damaged one, and what becomes of one written as an array of
/// rules. The file system is in memory, so there is nothing to clean up.
extension SubscriptionUpdaterTests {
    /// Long enough to be kept packed.
    private static let names = (0..<600).map { "ads\($0).example.com" }

    private func list(_ names: [String]) -> StubNetwork.Reply { text(names.joined(separator: "\n"), etag: "\"v1\"") }
    private func copyFile() throws -> URL {
        URL(fileURLWithPath: try #require(fileSystem.paths.first { $0.hasPrefix("/subs/last-good/") }))
    }
    private func copyWrites() -> Int { fileSystem.replacements.count { $0.url.path.hasPrefix("/subs/last-good/") } }
    /// The bytes that were written for a copy before the compact form.
    private func oldForm(_ rules: RuleList) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Array(rules))
    }

    /// The list fetched, committed, and due again with a server that says nothing changed, unless it is asked without validators.
    private func live(_ updater: SubscriptionUpdater, strategy: RuleImportStrategy = .replaceGroup) async throws -> Policy {
        net.reset { _ in self.list(Self.names) }
        try await updater.add(config(strategy: strategy))
        let first = try await updater.update(id: "s1", policy: emptyPolicy())
        clock.advance(by: 3601)
        net.reset { $0.headers["If-None-Match"] == nil ? self.list(Self.names) : .init(status: 304) }
        return first.policy
    }

    @Test("the copy is written compact, and a 304 with a good one asks once and writes it no more")
    func notModifiedWithAGoodCopy() async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        let file = try copyFile()
        let written = try fileSystem.read(file)
        #expect(written.starts(with: Data("{\"parts\":".utf8)) && written.count < Self.names.count * 40)
        #expect(try fileSystem.attributes(file).mode == 0o600)
        let result = try await updater.update(id: "s1", policy: policy)
        #expect(result.outcome == .notModified)
        #expect(result.policy.rules == policy.rules)
        #expect(net.seen.count == 1)
        #expect(copyWrites() == 1)
    }

    @Test("a 304 with no usable copy asks again for the whole list", arguments: ["missing", "old form cut short", "compact cut short", "unreadable"])
    func notModifiedWithoutAUsableCopy(damage: String) async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        let file = try copyFile()
        let good = try fileSystem.read(file)
        switch damage {
        case "missing": try fileSystem.remove(file)
        case "old form cut short": fileSystem.seed(file, Data("[ {".utf8))
        case "compact cut short": fileSystem.seed(file, good.prefix(good.count / 2))
        default: fileSystem.failNext(.read, at: file)
        }
        let result = try await updater.update(id: "s1", policy: policy)
        #expect(result.outcome == .updated(ruleCount: Self.names.count))
        #expect(net.seen.count == 2 && net.seen.last?.headers["If-None-Match"] == nil)
        #expect(try fileSystem.read(file) == good)
    }

    @Test("a copy in the old form is read, restores the list and is written compact")
    func oldFormIsUpgradedByA304() async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        var switched = policy
        switched.rules.switchOff([policy.rules[7].id])
        let file = try copyFile()
        let compact = try fileSystem.read(file)
        fileSystem.seed(file, try oldForm(switched.rules))
        let prepared = try await updater.prepare(id: "s1", policy: emptyPolicy())
        #expect(prepared.outcome == .notModified)
        #expect(prepared.policy.rules == switched.rules)
        #expect(try fileSystem.read(file) == oldForm(switched.rules), "nothing is written before the commit")
        try await updater.commit(try #require(prepared.pending))
        let written = try fileSystem.read(file)
        #expect(written != compact && written.first == UInt8(ascii: "{"))
        #expect(try fileSystem.attributes(file).mode == 0o600)
        #expect(try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1") == switched.rules)
    }

    @Test("an old copy that cannot be written again stays, and the success is recorded")
    func oldFormStaysWhenItCannotBeRewritten() async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        let file = try copyFile()
        let old = try oldForm(policy.rules)
        fileSystem.seed(file, old)
        let prepared = try await updater.prepare(id: "s1", policy: policy)
        fileSystem.failNext(.replace, at: file)
        try await updater.commit(try #require(prepared.pending))
        #expect(try fileSystem.read(file) == old)
        #expect(try await updater.statuses().first?.lastSuccess == clock.now())
    }

    @Test("writing the old copy again never goes over a newer one")
    func oldFormNeverReplacesANewerCopy() async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        fileSystem.seed(try copyFile(), try oldForm(policy.rules))
        let unchanged = try await updater.prepare(id: "s1", policy: policy)
        net.reset { _ in self.list(["new.example.com"]) }
        let newer = try await updater.prepare(id: "s1", policy: policy, force: true)
        try await updater.commit(try #require(newer.pending))
        try await updater.commit(try #require(unchanged.pending))
        #expect(try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1")?.count == 1)
    }

    @Test("a 304 leaves a group that differs only in its switches, and restores one that lost or gained an entry")
    func notModifiedTellsWhatTheGroupLacks() async throws {
        let updater = try makeUpdater()
        let policy = try await live(updater)
        var switched = policy
        switched.rules.switchOff([policy.rules[0].id, policy.rules[599].id])
        #expect(try await updater.prepare(id: "s1", policy: switched).policy.rules == switched.rules)
        var reordered = switched
        reordered.rules = RuleList(switched.rules.reversed())
        #expect(try await updater.prepare(id: "s1", policy: reordered).policy.rules == reordered.rules)
        var shorter = switched
        shorter.rules.removeRules(withIDs: [policy.rules[300].id])
        #expect(try await updater.prepare(id: "s1", policy: shorter).policy.rules.count == 600)
        var longer = switched
        var extra = policy.rules[0]
        extra.id = "extra"
        extra.destination = Destination(.domain, "extra.example.com")
        longer.rules.insert(extra, at: 300)
        #expect(try await updater.prepare(id: "s1", policy: longer).policy.rules.count == 600)
    }

    @Test("a 304 does not take what the group has besides the list when the strategy keeps it")
    func notModifiedKeepsOtherRulesOfAKeptGroup() async throws {
        let updater = try makeUpdater()
        var policy = try await live(updater, strategy: .retainExisting)
        var extra = policy.rules[0]
        extra.id = "extra"
        extra.destination = Destination(.domain, "extra.example.com")
        policy.rules.insert(extra, at: 0)
        #expect(try await updater.prepare(id: "s1", policy: policy).policy.rules == policy.rules)
    }

    @Test("too wide addresses of a long saved list are not restored")
    func tooWideAddressesOfALongListStayOut() async throws {
        let updater = try makeUpdater()
        try await updater.add(config())
        func entry(_ id: String, _ kind: DestinationKind, _ value: String) -> Rule {
            var rule = Rule(id: id, action: .deny, destination: Destination(kind, value))
            rule.groupID = "g1"
            return rule
        }
        var rules = (0..<600).map { entry("a\($0)", .ip, "203.0.\($0 / 256).\($0 % 256)") }
        rules.insert(entry("wide", .cidr, "0.0.0.0/1"), at: 300)
        var several = entry("several", .ip, "203.0.113.1")
        several.destination?.values = ["198.51.100.1-198.51.100.9", "128.0.0.0-255.255.255.255"]
        several.destination?.value = nil
        rules.append(several)
        try SubscriptionStore(directory: dir, fileSystem: fileSystem).saveLastGood(RuleList(rules), id: "s1")
        let restored = try #require(try await updater.restoringLastGood(id: "s1", in: emptyPolicy()))
        #expect(restored.rules.map(\.id) == (0..<600).map { "a\($0)" } + ["several"])
        #expect(restored.rules.last?.destination?.values == ["198.51.100.1-198.51.100.9"])
    }
}
