import Foundation
import HTTPTransport
import PolicyCore
import Testing

@testable import SubscriptionUpdater

/// Nobody watches the service, so a bad answer must never replace a good list, and what a list leaves out must be countable.
extension SubscriptionUpdaterTests {
    private func listReply(_ body: String, headers: [String: String] = [:]) -> StubNetwork.Reply {
        .init(status: 200, headers: ["Content-Type": "text/plain"].merging(headers) { _, new in new }, body: Data(body.utf8))
    }
    private func names(_ count: Int) -> String { (0..<count).map { "host\($0).example.com\n" }.joined() }
    private func savedState() throws -> SubscriptionState { try #require(SubscriptionStore(directory: dir, fileSystem: fileSystem).load().first).state }
    private func lastGoodCount() throws -> Int? { try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1")?.count }

    /// A list of `count` names downloaded, applied and committed.
    private func goodList(_ count: Int, _ updater: SubscriptionUpdater) async throws -> Policy {
        net.reset { _ in self.listReply(self.names(count), headers: ["ETag": "\"good\""]) }
        try await updater.add(config())
        return try await updater.update(id: "s1", policy: emptyPolicy()).policy
    }

    /// The next due update answers with `reply`: the failure message, after checking that the good version is untouched.
    private func refusal(
        of reply: StubNetwork.Reply, keeping policy: Policy, updater: SubscriptionUpdater, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> String {
        let before = try savedState()
        clock.advance(by: 100_000)
        net.reset { _ in reply }
        let result = try await updater.update(id: "s1", policy: policy)
        #expect(result.policy.rules.map(\.id) == policy.rules.map(\.id), sourceLocation: sourceLocation)
        #expect(result.pending == nil, sourceLocation: sourceLocation)
        let after = try savedState()
        #expect(after.etag == before.etag && after.ruleCount == before.ruleCount && after.lastSuccess == before.lastSuccess, sourceLocation: sourceLocation)
        #expect(try lastGoodCount() == policy.rules.count, sourceLocation: sourceLocation)
        #expect(after.lastAttempt == clock.now() && after.nextDue != nil, sourceLocation: sourceLocation)
        return try #require(result.outcome.failureMessage, "the update must fail", sourceLocation: sourceLocation)
    }

    @Test("names that would block every site under them are skipped, counted and a few of them kept")
    func publicSuffixNamesAreSkippedCountedAndAFewKept() async throws {
        let suffixes: Set = ["co.uk", "a.ck", "b.ck", "c.ck", "d.ck", "e.ck"]
        let store = try SubscriptionStore(directory: dir, fileSystem: fileSystem)
        let updater = SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(transport: net.transport), clock: clock, isPublicSuffix: { suffixes.contains($0) })
        net.reset { _ in self.listReply("co.uk\n||co.uk^\nads.co.uk\n0.0.0.0 a.ck b.ck\nc.ck\nd.ck\ne.ck\n@@||co.uk^\n") }
        try await updater.add(config())
        let result = try await updater.update(id: "s1", policy: emptyPolicy())
        #expect(result.policy.rules.compactMap(\.destination?.value) == ["ads.co.uk"])
        let state = try savedState()
        #expect(state.parseCounts?["publicSuffixes"] == 7, "one line each, the hosts line once")
        #expect(state.rejectedLineCount == 7)
        #expect(state.publicSuffixExamples == ["co.uk", "a.ck", "b.ck", "c.ck", "d.ck"])
    }

    /// Before, every entry arrived marked "outgoing", which a blocklist group refuses, so no such list could be downloaded.
    @Test("a .lsrules blocklist is held to the same rule as a list of names, and a rule group is left as written")
    func lsrulesBlocklistSkipsPublicSuffixes() async throws {
        let body = """
            {"denied-remote-domains": ["co.uk", "com", "ads.co.uk"],
             "denied-remote-hosts": ["co.uk"]}
            """
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        net.reset { _ in self.listReply(body) }
        try await updater.add(config())
        let result = try await updater.update(id: "s1", policy: emptyPolicy())
        let domains = result.policy.rules.filter { $0.destination?.kind == .domain }.compactMap(\.destination?.value)
        #expect(domains == ["ads.co.uk"])
        #expect(result.policy.rules.filter { $0.destination?.kind == .host }.count == 1, "a host is one name, not all below it")
        let state = try savedState()
        #expect(state.parseCounts?["publicSuffixes"] == 2 && state.rejectedLineCount == 2)
        #expect(state.publicSuffixExamples == ["co.uk", "com"])

        try await updater.add(SubscriptionConfig(id: "rg", url: url, kind: .ruleGroup, groupID: "g2"))
        let group = try await updater.update(id: "rg", policy: emptyPolicy())
        #expect(group.outcome == .updated(ruleCount: 4))
    }

    @Test("a rules array naming several domains keeps the ones that are not suffixes")
    func rulesArrayKeepsTheDomainsThatAreNotSuffixes() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        let body = """
            {"rules": [{"action": "deny", "process": "any", "remote-domains": ["co.uk", "ads.example.com"]},
                       {"action": "deny", "process": "any", "remote-domains": "com"}]}
            """
        net.reset { _ in self.listReply(body) }
        try await updater.add(config())
        let result = try await updater.update(id: "s1", policy: emptyPolicy())
        #expect(result.outcome == .updated(ruleCount: 1))
        let destination = try #require(result.policy.rules.first?.destination)
        #expect((destination.values ?? destination.value.map { [$0] }) == ["ads.example.com"])
    }

    @Test("an answer that is not a list keeps the good one")
    func answerThatIsNotAListKeepsTheGoodOne() async throws {
        let updater = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        let good = try await goodList(200, updater)
        let bodies = [
            "", "\n\n", "# the list is empty today\n", "<!-- proxy -->\n<!DOCTYPE html><html>blocked</html>", "<center><h1>502 Bad Gateway</h1></center>",
            "  <script>location='https://portal.example.com'</script>", "{\"error\": \"quota exceeded\"}", "Service unavailable\n",
            "portal.example.com\n"
        ]
        for body in bodies {
            let message = try await refusal(of: listReply(body), keeping: good, updater: updater)
            #expect(!message.isEmpty, "\(body)")
        }
        let page = try await refusal(of: listReply("<center>down</center>"), keeping: good, updater: updater)
        #expect(page == "Not a usable list: it is a web page, not a list")
    }

    @Test("a list of fewer than half the entries is refused until a forced update accepts it")
    func muchSmallerListIsRefusedUntilForced() async throws {
        let updater = try makeUpdater()
        let good = try await goodList(200, updater)
        let message = try await refusal(of: listReply(names(99)), keeping: good, updater: updater)
        #expect(message == "The new version has only 99 entries, down from 200, so the old one was kept. Update Without Cache (--force) accepts it")
        let forced = try await updater.update(id: "s1", policy: good, force: true)
        #expect(forced.outcome == .updated(ruleCount: 99))
        #expect(try lastGoodCount() == 99)
    }

    @Test("half the entries are enough, and a short list may shrink freely", arguments: [(200, 100), (99, 1), (100, 50), (5000, 4000)])
    func halfTheEntriesAreEnoughAndShortListsMayShrink(before: Int, after: Int) async throws {
        let updater = try makeUpdater()
        let good = try await goodList(before, updater)
        clock.advance(by: 3601)
        net.reset { _ in self.listReply(self.names(after)) }
        let result = try await updater.update(id: "s1", policy: good)
        #expect(result.outcome == .updated(ruleCount: after))
    }

    @Test("a body shorter than the server announced is refused")
    func bodyShorterThanAnnouncedIsRefused() async throws {
        let updater = try makeUpdater()
        let good = try await goodList(200, updater)
        let half = names(150)
        let announced = half.utf8.count * 2
        let message = try await refusal(of: listReply(half, headers: ["Content-Length": "\(announced)"]), keeping: good, updater: updater)
        #expect(message == "The download was cut off: \(half.utf8.count) of \(announced) bytes arrived")
    }

    /// A compressed answer announces the compressed length, which may exceed the length of a tiny decoded body.
    @Test("the announced length of a compressed answer is not compared")
    func announcedLengthOfACompressedAnswerIsNotCompared() async throws {
        let updater = try makeUpdater()
        net.reset { _ in self.listReply("ads.example.com\n", headers: ["Content-Length": "40", "Content-Encoding": "gzip"]) }
        try await updater.add(config())
        let result = try await updater.update(id: "s1", policy: emptyPolicy())
        #expect(result.outcome == .updated(ruleCount: 1))
    }

    @Test("a redirect to plain http keeps the good list and asks nothing over http")
    func redirectToHTTPKeepsTheGoodList() async throws {
        let updater = try makeUpdater()
        let good = try await goodList(200, updater)
        let redirect = StubNetwork.Reply(status: 302, headers: ["Location": "http://lists.example.com/list.txt"])
        let message = try await refusal(of: redirect, keeping: good, updater: updater)
        #expect(message.hasPrefix("Redirect refused"))
        #expect(!net.seen.contains { $0.url.scheme != "https" })
    }

    @Test("a broken connection and an error status are recorded in plain words")
    func failuresAreRecordedInPlainWords() async throws {
        let transport = FetchError.transport("URLError -1005").errorDescription
        #expect(transport == "The connection broke before the whole answer arrived (URLError -1005)")
        #expect(FetchError.transport("reset").errorDescription == "The server could not be reached (reset)")
        #expect(FetchError.httpStatus(404).errorDescription == "The server answered with HTTP status 404 (there is no list at this address)")
        #expect(FetchError.httpStatus(503).errorDescription == "The server answered with HTTP status 503 (the server has a problem)")
    }

    @Test("a version the caller could not store shows on the list and changes nothing about the live one")
    func unstoredVersionShowsOnTheList() async throws {
        let updater = try makeUpdater()
        _ = try await goodList(1, updater)
        let before = try savedState()
        clock.advance(by: 3601)
        let retryAt = clock.now().addingTimeInterval(10)
        try await updater.recordUnstored(id: "s1", message: "disk full", retryAt: retryAt)
        let after = try savedState()
        #expect(after.lastError == "disk full" && after.consecutiveFailures == 1)
        #expect(after.lastAttempt == clock.now() && after.nextDue == retryAt && after.lastSuccess == before.lastSuccess)
        #expect(after.etag == before.etag && after.ruleCount == 1)
        try await updater.recordUnstored(id: "gone", message: "x", retryAt: retryAt)
        #expect(try await updater.statuses().map(\.id) == ["s1"])
    }
}
