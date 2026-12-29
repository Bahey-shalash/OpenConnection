import FileSystemPort
import Foundation
import HTTPTransport
import PolicyCore
import PortsTestSupport
import SharedTestSupport
import Testing

@testable import SubscriptionUpdater

/// The updater over an in-memory file system, a scripted network and a manual clock. Topics are split by file:
/// `+Schedule`, `+Rules`, `+Lists`, `+Robustness` and `+CommitAfterApply`.
struct SubscriptionUpdaterTests {
    let dir = URL(fileURLWithPath: "/subs")
    let fileSystem = InMemoryFileSystem()
    let net = StubNetwork()
    let clock = ManualClock(now: Date(timeIntervalSince1970: 1_800_000_000))
    let url = "https://lists.example.com/list.txt"

    init() throws { try fileSystem.createDirectory(dir, mode: 0o700) }

    func makeUpdater(
        limits: FetchLimits = FetchLimits(), lsrules: LSRulesParser? = nil, backoff: BackoffPolicy = BackoffPolicy(base: 300, maximum: 3600),
        directory: URL? = nil, transport: (any HTTPTransport)? = nil
    ) throws -> SubscriptionUpdater {
        let store = try SubscriptionStore(directory: directory ?? dir, fileSystem: fileSystem)
        let c = clock
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(limits: limits, transport: transport ?? net.transport), clock: c, backoff: backoff,
            lsrulesParser: lsrules, isPublicSuffix: { $0 == "co.uk" })
    }

    func config(kind: SubscriptionKind = .blocklist, strategy: RuleImportStrategy = .replaceGroup, url: String? = nil) -> SubscriptionConfig {
        SubscriptionConfig(id: "s1", url: url ?? self.url, kind: kind, groupID: "g1", updateInterval: 3600, strategy: strategy)
    }

    func emptyPolicy() -> Policy { Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)]) }

    func text(_ s: String, etag: String? = "\"v1\"") -> StubNetwork.Reply {
        var h = ["Content-Type": "text/plain"]
        if let etag { h["ETag"] = etag }
        h["Last-Modified"] = "Wed, 21 Oct 2026 07:28:00 GMT"
        return .init(status: 200, headers: h, body: Data(s.utf8))
    }

    @Test("a fresh fetch is parsed, applied and persisted")
    func freshFetchParsesAndAppliesAndPersists() async throws {
        net.reset { _ in self.text("ads.example.com\n0.0.0.0 track.example.net\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(r.outcome == .updated(ruleCount: 2))
        #expect(r.policy.rules.count == 2)
        #expect(r.policy.rules.allSatisfy { $0.groupID == "g1" && $0.action == .deny })
        #expect(r.status.phase == .upToDate)
        #expect(r.status.nextDue == clock.now().addingTimeInterval(3600))
        // State survives a new updater/store instance.
        let u2 = try makeUpdater()
        let st = try await u2.statuses()
        #expect(st.first?.ruleCount == 2)
        #expect(st.first?.lastSuccess == clock.now())
        #expect(try fileSystem.attributes(dir.appendingPathComponent("subscriptions.json")).mode == 0o600)
    }

    @Test("a not-modified answer sends the validators and keeps the rules")
    func notModifiedSendsValidatorsAndKeepsRules() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        clock.advance(by: 3601)
        let sent = LockedBox<[String: String]>([:])
        net.reset { req in
            sent.value = req.headers
            return .init(status: 304)
        }
        let second = try await u.update(id: "s1", policy: first.policy)
        #expect(sent.value["If-None-Match"] == "\"v1\"")
        #expect(sent.value["If-Modified-Since"] == "Wed, 21 Oct 2026 07:28:00 GMT")
        #expect(second.outcome == .notModified)
        #expect(second.policy.rules.count == 1)
        #expect(second.status.lastSuccess == clock.now())
        #expect(second.status.ruleCount == 1)
        #expect(second.status.consecutiveFailures == 0)
        // force sends no validators
        net.reset { req in
            sent.value = req.headers
            return self.text("ads.example.com\nnew.example.com\n")
        }
        let forced = try await u.update(id: "s1", policy: second.policy, force: true)
        #expect(sent.value["If-None-Match"] == nil)
        #expect(forced.outcome == .updated(ruleCount: 2))
    }

    @Test("a not-modified answer restores the rules when the policy lost them")
    func notModifiedRestoresRulesIfPolicyLostThem() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        _ = try await u.update(id: "s1", policy: emptyPolicy())
        clock.advance(by: 3601)
        net.reset { _ in .init(status: 304) }
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(r.outcome == .notModified)
        #expect(r.policy.rules.count == 1)
    }

    @Test("a body over the limit is rejected, streamed or declared")
    func oversizeBodyRejectedStreamedAndDeclared() async throws {
        let big = String(repeating: "a.example.com\n", count: 1000)
        net.reset { _ in self.text(big) }
        let u = try makeUpdater(limits: FetchLimits(maximumBodyBytes: 1000))
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        let msg = try #require(r.outcome.failureMessage, "expected failure")
        #expect(msg.contains("exceeds 1000"), "\(msg)")
        #expect(r.policy.rules.isEmpty)
        // Declared Content-Length path
        net.reset { _ in
            var rep = self.text(big)
            rep.headers["Content-Length"] = "\(big.utf8.count)"
            return rep
        }
        clock.advance(by: 10_000)
        let r2 = try await u.update(id: "s1", policy: emptyPolicy())
        let m2 = try #require(r2.outcome.failureMessage, "expected failure")
        #expect(m2.contains("exceeds"), "\(m2)")
    }

    @Test("a redirect down to http is refused")
    func redirectDowngradeToHTTPRefused() async throws {
        net.reset { req in
            req.url.scheme == "https" ? .init(status: 302, headers: ["Location": "http://lists.example.com/list.txt"]) : self.text("evil.example.com\n")
        }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        let msg = try #require(r.outcome.failureMessage, "expected failure")
        #expect(msg.contains("Redirect"), "\(msg)")
        #expect(!net.seen.contains { $0.url.scheme == "http" })
        #expect(r.policy.rules.isEmpty)
    }

    @Test("an https redirect is followed and a loop is cut by the limit")
    func httpsRedirectFollowedAndLimited() async throws {
        net.reset { req in
            if req.url.path == "/list.txt" { return .init(status: 301, headers: ["Location": "https://cdn.example.com/real.txt"]) }
            return self.text("ads.example.com\n")
        }
        let u = try makeUpdater()
        try await u.add(config())
        let ok = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(ok.outcome == .updated(ruleCount: 1))
        // loop is cut by the redirect limit
        net.reset { req in .init(status: 302, headers: ["Location": "https://lists.example.com/\(req.url.path)x"]) }
        clock.advance(by: 10_000)
        let bad = try await u.update(id: "s1", policy: ok.policy)
        let msg = try #require(bad.outcome.failureMessage, "expected failure")
        #expect(msg.contains("redirects"), "\(msg)")
        #expect(bad.policy.rules.count == 1)
    }

    @Test("an insecure or credentialled URL is refused, and a redirect to credentials fails")
    func rejectsCredentialRedirectAndInsecureConfig() async throws {
        #expect(throws: (any Error).self) { try config(url: "http://x.example.com/a").validate() }
        #expect(throws: (any Error).self) { try config(url: "https://u:p@x.example.com/a").validate() }
        var short = config()
        short.updateInterval = 60
        #expect(throws: (any Error).self) { try short.validate() }
        net.reset { _ in .init(status: 302, headers: ["Location": "https://user:pw@evil.example.com/"]) }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(r.outcome.failureMessage != nil, "expected failure")
    }

    @Test("a body that does not parse keeps the last good version")
    func parseFailureKeepsLastGoodVersion() async throws {
        net.reset { _ in self.text("ads.example.com\ntrack.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let good = try await u.update(id: "s1", policy: emptyPolicy())
        let goodState = try await u.statuses()[0]
        for body in ["<!DOCTYPE html><html>captive portal</html>", "http://not-a-domain/path\nads*.wild.example\n", ""] {
            clock.advance(by: 3601)
            net.reset { _ in self.text(body, etag: "\"v2\"") }
            let bad = try await u.update(id: "s1", policy: good.policy)
            #expect(bad.outcome.failureMessage != nil, "body \(body.prefix(10)) should fail")
            #expect(bad.policy.rules.count == 2)
            #expect(bad.status.ruleCount == 2)
            #expect(bad.status.lastSuccess == goodState.lastSuccess)
            #expect(bad.status.phase == .failing)
            #expect(bad.status.lastError != nil)
        }
        // validators of the bad response must not have been stored: next request still sends the good ETag
        clock.advance(by: 100_000)
        let sent = LockedBox<String?>(nil)
        net.reset { req in
            sent.value = req.headers["If-None-Match"]
            return .init(status: 304)
        }
        let r = try await u.update(id: "s1", policy: good.policy)
        #expect(sent.value == "\"v1\"")
        #expect(r.outcome == .notModified)
        let kept = try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1")
        #expect(kept?.count == 2)
    }

    @Test("a 304 without validators is an error")
    func unexpected304WithoutValidatorsIsAnError() async throws {
        net.reset { _ in .init(status: 304) }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        #expect(r.outcome.failureMessage != nil, "expected failure")
    }

    @Test("a disabled list is skipped and its removal cleans up")
    func disabledSubscriptionIsSkippedAndRemovalCleansUp() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        _ = try await u.update(id: "s1", policy: emptyPolicy())
        try await u.setActive(id: "s1", false)
        let r = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
        #expect(r.outcome == .skipped)
        #expect(r.status.phase == .disabled)
        try await u.remove(id: "s1")
        let st = try await u.statuses()
        #expect(st.isEmpty)
        #expect(try SubscriptionStore(directory: dir, fileSystem: fileSystem).loadLastGood(id: "s1") == nil)
        #expect(throws: (any Error).self) { try SubscriptionStore(directory: dir.appendingPathComponent("missing")) }
    }

    @Test("updating what is due runs every due list")
    func updateDueRunsAllDueSubscriptions() async throws {
        net.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        var c2 = config()
        c2.id = "s2"
        c2.groupID = "g2"
        try await u.add(c2)
        var p = emptyPolicy()
        p.groups!.append(RuleGroup(id: "g2", enabled: true, isBlocklist: true))
        let (policy, results) = try await u.updateDue(policy: p)
        #expect(results.count == 2)
        #expect(policy.rules.count == 2)
    }
}
