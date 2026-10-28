import XCTest
import PolicyCore
@testable import SubscriptionUpdater

// MARK: stub network (no real sockets: URLProtocol only)

final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var chunks: Int = 1
    }
    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.seen.append(request)
        let h = Self.handler
        Self.lock.unlock()
        guard let reply = h?(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        if (300..<400).contains(reply.status), let loc = reply.headers["Location"], let target = URL(string: loc, relativeTo: url) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target.absoluteURL), redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let n = max(1, reply.chunks)
        let size = max(1, reply.body.count / n)
        var offset = 0
        while offset < reply.body.count {
            let end = min(reply.body.count, offset + size)
            client?.urlProtocol(self, didLoad: reply.body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static func reset(_ h: @escaping (URLRequest) -> Reply) {
        lock.lock()
        handler = h
        seen = []
        lock.unlock()
    }
}

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return t
    }
    func advance(_ s: TimeInterval) {
        lock.lock()
        t = t.addingTimeInterval(s)
        lock.unlock()
    }
}

final class SubscriptionUpdaterTests: XCTestCase {
    var dir: URL!
    let clock = MutableClock(Date(timeIntervalSince1970: 1_800_000_000))
    let url = "https://lists.example.com/list.txt"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func makeUpdater(limits: FetchLimits = FetchLimits(), lsrules: LSRulesParser? = nil, backoff: BackoffPolicy = BackoffPolicy(base: 300, maximum: 3600))
        throws -> SubscriptionUpdater
    {
        let store = try SubscriptionStore(directory: dir)
        let c = clock
        return SubscriptionUpdater(
            store: store, fetcher: HTTPSFetcher(limits: limits, protocolClasses: [StubProtocol.self]), clock: { c.now }, backoff: backoff,
            lsrulesParser: lsrules)
    }
    func config(kind: SubscriptionKind = .blocklist, strategy: RuleImportStrategy = .replaceGroup, url: String? = nil) -> SubscriptionConfig {
        SubscriptionConfig(id: "s1", url: url ?? self.url, kind: kind, groupID: "g1", updateInterval: 3600, strategy: strategy)
    }
    func emptyPolicy() -> Policy { Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: true)]) }
    func text(_ s: String, etag: String? = "\"v1\"") -> StubProtocol.Reply {
        var h = ["Content-Type": "text/plain"]
        if let etag { h["ETag"] = etag }
        h["Last-Modified"] = "Wed, 21 Oct 2026 07:28:00 GMT"
        return .init(status: 200, headers: h, body: Data(s.utf8))
    }

    // MARK: tests

    func testFreshFetchParsesAndAppliesAndPersists() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n0.0.0.0 track.example.net\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(r.outcome, .updated(ruleCount: 2))
        XCTAssertEqual(r.policy.rules.count, 2)
        XCTAssertTrue(r.policy.rules.allSatisfy { $0.groupID == "g1" && $0.action == .deny })
        XCTAssertEqual(r.status.phase, .upToDate)
        XCTAssertEqual(r.status.nextDue, clock.now.addingTimeInterval(3600))
        // State survives a new updater/store instance.
        let u2 = try makeUpdater()
        let st = try await u2.statuses()
        XCTAssertEqual(st.first?.ruleCount, 2)
        XCTAssertEqual(st.first?.lastSuccess, clock.now)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("subscriptions.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testNotModifiedSendsValidatorsAndKeepsRules() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        clock.advance(3601)
        StubProtocol.reset { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
            XCTAssertEqual(req.value(forHTTPHeaderField: "If-Modified-Since"), "Wed, 21 Oct 2026 07:28:00 GMT")
            return .init(status: 304)
        }
        let second = try await u.update(id: "s1", policy: first.policy)
        XCTAssertEqual(second.outcome, .notModified)
        XCTAssertEqual(second.policy.rules.count, 1)
        XCTAssertEqual(second.status.lastSuccess, clock.now)
        XCTAssertEqual(second.status.ruleCount, 1)
        XCTAssertEqual(second.status.consecutiveFailures, 0)
        // force sends no validators
        StubProtocol.reset { req in
            XCTAssertNil(req.value(forHTTPHeaderField: "If-None-Match"))
            return self.text("ads.example.com\nnew.example.com\n")
        }
        let forced = try await u.update(id: "s1", policy: second.policy, force: true)
        XCTAssertEqual(forced.outcome, .updated(ruleCount: 2))
    }

    func testNotModifiedRestoresRulesIfPolicyLostThem() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        _ = try await u.update(id: "s1", policy: emptyPolicy())
        clock.advance(3601)
        StubProtocol.reset { _ in .init(status: 304) }
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(r.outcome, .notModified)
        XCTAssertEqual(r.policy.rules.count, 1)
    }

    func testScheduleSkipsUntilDue() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        var due = try await u.dueIDs()
        XCTAssertEqual(due, ["s1"])
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        due = try await u.dueIDs()
        XCTAssertEqual(due, [])
        let again = try await u.update(id: "s1", policy: r.policy)
        XCTAssertEqual(again.outcome, .skipped)
        XCTAssertEqual(StubProtocol.seen.count, 1)
        clock.advance(3600)
        due = try await u.dueIDs()
        XCTAssertEqual(due, ["s1"])
        let wake = try await u.nextWake()
        XCTAssertNotNil(wake)
    }

    /// The default: fetched once when added (retried until that works), then only when asked. Nothing is scheduled.
    func testAManualListIsFetchedOnceThenOnlyOnRequest() async throws {
        let manual = SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1")
        XCTAssertFalse(manual.updatesAutomatically)
        XCTAssertNoThrow(try manual.validate())
        StubProtocol.reset { _ in .init(status: 503) }
        let u = try makeUpdater()
        try await u.add(manual)
        let failed = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(failed.status.nextDue, clock.now.addingTimeInterval(300), "the first download is retried")
        clock.advance(300)
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(first.outcome, .updated(ruleCount: 1))
        XCTAssertNil(first.status.nextDue)
        clock.advance(400 * 86_400)
        var due = try await u.dueIDs()
        XCTAssertEqual(due, [])
        var wake = try await u.nextWake()
        XCTAssertNil(wake)
        StubProtocol.reset { _ in .init(status: 503) }
        let later = try await u.update(id: "s1", policy: first.policy, force: true)
        XCTAssertEqual(later.status.phase, .failing)
        XCTAssertNil(later.status.nextDue, "after a first success a failure is not retried on its own")
        due = try await u.dueIDs()
        XCTAssertEqual(due, [])
        wake = try await u.nextWake()
        XCTAssertNil(wake)
        XCTAssertThrowsError(try SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1", updateInterval: 60).validate())
    }

    /// Changing the schedule after the list was added: the next update counts from the last success.
    func testTheScheduleCanBeChangedLater() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(SubscriptionConfig(id: "s1", url: url, kind: .blocklist, groupID: "g1"))
        try await u.setInterval(id: "s1", 604_800)
        var st = try await u.statuses()[0]
        XCTAssertEqual(st.nextDue, clock.now, "the first download stays pending")
        let first = try await u.update(id: "s1", policy: emptyPolicy())
        let success = clock.now
        XCTAssertEqual(first.status.nextDue, success.addingTimeInterval(604_800))
        clock.advance(86_400)
        try await u.setInterval(id: "s1", 2_592_000)
        st = try await u.statuses()[0]
        XCTAssertEqual(st.nextDue, success.addingTimeInterval(2_592_000))
        try await u.setInterval(id: "s1", SubscriptionConfig.manualInterval)
        st = try await u.statuses()[0]
        XCTAssertNil(st.nextDue)
        let wake = try await u.nextWake()
        XCTAssertNil(wake)
        do {
            try await u.setInterval(id: "s1", 60)
            XCTFail("an interval under an hour is refused")
        } catch {}
        st = try await u.statuses()[0]
        XCTAssertNil(st.nextDue, "a refused change leaves the list as it was")
    }

    func testOversizeBodyRejectedStreamedAndDeclared() async throws {
        let big = String(repeating: "a.example.com\n", count: 1000)
        StubProtocol.reset { _ in self.text(big) }
        let u = try makeUpdater(limits: FetchLimits(maximumBodyBytes: 1000))
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed(let msg) = r.outcome else { return XCTFail("expected failure") }
        XCTAssertTrue(msg.contains("exceeds 1000"), msg)
        XCTAssertTrue(r.policy.rules.isEmpty)
        // Declared Content-Length path
        StubProtocol.reset { _ in
            var rep = self.text(big)
            rep.headers["Content-Length"] = "\(big.utf8.count)"
            return rep
        }
        clock.advance(10_000)
        let r2 = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed(let m2) = r2.outcome else { return XCTFail() }
        XCTAssertTrue(m2.contains("exceeds"), m2)
    }

    func testRedirectDowngradeToHTTPRefused() async throws {
        StubProtocol.reset { req in
            req.url!.scheme == "https" ? .init(status: 302, headers: ["Location": "http://lists.example.com/list.txt"]) : self.text("evil.example.com\n")
        }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed(let msg) = r.outcome else { return XCTFail() }
        XCTAssertTrue(msg.contains("Redirect"), msg)
        XCTAssertFalse(StubProtocol.seen.contains { $0.url?.scheme == "http" })
        XCTAssertTrue(r.policy.rules.isEmpty)
    }

    func testHTTPSRedirectFollowedAndLimited() async throws {
        StubProtocol.reset { req in
            if req.url!.path == "/list.txt" { return .init(status: 301, headers: ["Location": "https://cdn.example.com/real.txt"]) }
            return self.text("ads.example.com\n")
        }
        let u = try makeUpdater()
        try await u.add(config())
        let ok = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(ok.outcome, .updated(ruleCount: 1))
        // loop is cut by the redirect limit
        StubProtocol.reset { req in .init(status: 302, headers: ["Location": "https://lists.example.com/\(req.url!.path)x"]) }
        clock.advance(10_000)
        let bad = try await u.update(id: "s1", policy: ok.policy)
        guard case .failed(let msg) = bad.outcome else { return XCTFail() }
        XCTAssertTrue(msg.contains("redirects"), msg)
        XCTAssertEqual(bad.policy.rules.count, 1)
    }

    func testRejectsCredentialRedirectAndInsecureConfig() async throws {
        XCTAssertThrowsError(try config(url: "http://x.example.com/a").validate())
        XCTAssertThrowsError(try config(url: "https://u:p@x.example.com/a").validate())
        var short = config()
        short.updateInterval = 60
        XCTAssertThrowsError(try short.validate())
        StubProtocol.reset { _ in .init(status: 302, headers: ["Location": "https://user:pw@evil.example.com/"]) }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed = r.outcome else { return XCTFail() }
    }

    func testParseFailureKeepsLastGoodVersion() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\ntrack.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        let good = try await u.update(id: "s1", policy: emptyPolicy())
        let goodState = try await u.statuses()[0]
        for body in ["<!DOCTYPE html><html>captive portal</html>", "http://not-a-domain/path\n*.wild.example\n", ""] {
            clock.advance(3601)
            StubProtocol.reset { _ in self.text(body, etag: "\"v2\"") }
            let bad = try await u.update(id: "s1", policy: good.policy)
            guard case .failed = bad.outcome else { return XCTFail("body \(body.prefix(10)) should fail") }
            XCTAssertEqual(bad.policy.rules.count, 2)
            XCTAssertEqual(bad.status.ruleCount, 2)
            XCTAssertEqual(bad.status.lastSuccess, goodState.lastSuccess)
            XCTAssertEqual(bad.status.phase, .failing)
            XCTAssertNotNil(bad.status.lastError)
        }
        // validators of the bad response must not have been stored: next request still sends the good ETag
        clock.advance(100_000)
        StubProtocol.reset { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
            return .init(status: 304)
        }
        let r = try await u.update(id: "s1", policy: good.policy)
        XCTAssertEqual(r.outcome, .notModified)
        let kept = try SubscriptionStore(directory: dir).loadLastGood(id: "s1")
        XCTAssertEqual(kept?.count, 2)
    }

    func testExponentialBackoffWithInjectedClock() async throws {
        StubProtocol.reset { _ in .init(status: 503) }
        let u = try makeUpdater()
        try await u.add(config())
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            let t0 = clock.now
            let r = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
            delays.append(r.status.nextDue!.timeIntervalSince(t0))
            clock.advance(delays.last!)
        }
        XCTAssertEqual(delays, [300, 600, 1200, 2400, 3600, 3600])
        var due = try await u.dueIDs()
        XCTAssertEqual(due, ["s1"])
        let st = try await u.statuses()[0]
        XCTAssertEqual(st.consecutiveFailures, 6)
        // Not due before the backoff elapses
        _ = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
        due = try await u.dueIDs()
        XCTAssertEqual(due, [])
        clock.advance(3599)
        due = try await u.dueIDs()
        XCTAssertEqual(due, [])
        clock.advance(1)
        due = try await u.dueIDs()
        XCTAssertEqual(due, ["s1"])
        // Success resets the counter
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let ok = try await u.update(id: "s1", policy: emptyPolicy())
        XCTAssertEqual(ok.status.consecutiveFailures, 0)
        XCTAssertNil(ok.status.lastError)
        XCTAssertEqual(BackoffPolicy().delay(afterFailures: 1000), 86_400)
    }

    func testStrategyApplicationPreservesDisabledState() async throws {
        StubProtocol.reset { _ in self.text("a.example.com\nb.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config(strategy: .replaceGroup))
        var r = try await u.update(id: "s1", policy: emptyPolicy())
        var policy = r.policy
        // User disables one entry (false-positive handling) and the whole group stays enabled/disabled as-is.
        let disabledID = policy.rules.first { $0.destination?.value == "a.example.com" }!.id
        let idx = policy.rules.firstIndex { $0.id == disabledID }!
        policy.rules[idx].enabled = false
        policy.groups![0].enabled = false
        // Also an unrelated group's rule must be untouched.
        policy.groups!.append(RuleGroup(id: "other"))
        var other = Rule(id: "o1", action: .allow, destination: Destination(.domain, "keep.example"))
        other.groupID = "other"
        policy.rules.append(other)
        clock.advance(3601)
        StubProtocol.reset { _ in self.text("a.example.com\nc.example.com\n", etag: "\"v2\"") }
        r = try await u.update(id: "s1", policy: policy)
        XCTAssertEqual(r.outcome, .updated(ruleCount: 2))
        let inGroup = r.policy.rules.filter { $0.groupID == "g1" }
        XCTAssertEqual(Set(inGroup.compactMap { $0.destination?.value }), ["a.example.com", "c.example.com"])
        XCTAssertEqual(inGroup.first { $0.id == disabledID }?.enabled, false)
        XCTAssertNotEqual(inGroup.first { $0.destination?.value == "c.example.com" }?.enabled, false)
        XCTAssertEqual(r.policy.groups?.first { $0.id == "g1" }?.enabled, false)
        XCTAssertTrue(r.policy.rules.contains { $0.id == "o1" })
    }

    func testRetainExistingKeepsExistingRulesAndAddsNew() async throws {
        StubProtocol.reset { _ in self.text("a.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config(strategy: .retainExisting))
        var r = try await u.update(id: "s1", policy: emptyPolicy())
        var policy = r.policy
        policy.rules[0].enabled = false
        clock.advance(3601)
        StubProtocol.reset { _ in self.text("a.example.com\nb.example.com\n", etag: "\"v2\"") }
        r = try await u.update(id: "s1", policy: policy)
        XCTAssertEqual(r.policy.rules.count, 2)
        XCTAssertEqual(r.policy.rules.filter { $0.enabled == false }.count, 1)
        // Removed upstream entries stay under retainExisting (documented behavior of that strategy).
        clock.advance(3601)
        StubProtocol.reset { _ in self.text("b.example.com\n", etag: "\"v3\"") }
        r = try await u.update(id: "s1", policy: r.policy)
        XCTAssertEqual(r.policy.rules.count, 2)
    }

    func testLSRulesInjectedParserAndNewAllowRulesDisabled() async throws {
        let parser: LSRulesParser = { data, group in
            XCTAssertEqual(group, "g1")
            var allow = Rule(id: "r-allow", action: .allow, destination: Destination(.domain, "ok.example.com"))
            var deny = Rule(id: "r-deny", action: .deny, destination: Destination(.domain, "bad.example.com"))
            allow.groupID = group
            deny.groupID = group
            return [allow, deny]
        }
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(#"{"name":"x","rules":[]}"#.utf8)) }
        let u = try makeUpdater(lsrules: parser)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: false)]))
        XCTAssertEqual(r.outcome, .updated(ruleCount: 2))
        XCTAssertEqual(r.policy.rules.first { $0.id == "r-allow" }?.enabled, false)
        XCTAssertNotEqual(r.policy.rules.first { $0.id == "r-deny" }?.enabled, false)
    }

    func testLSRulesPolicyCoreParserImportsRealDocument() async throws {
        let body =
            #"{"name":"Updates","rules":[{"action":"allow","process":"/Applications/LaunchBar.app/Contents/MacOS/LaunchBar","#
            + #""remote-hosts":"sw-update.obdev.at"},{"action":"deny","process":"any","remote-domains":["bad.example.com"]}],"future-key":1}"#
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(body.utf8)) }
        let u = try makeUpdater(lsrules: LSRulesParsers.policyCore)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: Policy(rules: [], groups: [RuleGroup(id: "g1", enabled: true, isBlocklist: false)]))
        XCTAssertEqual(r.outcome, .updated(ruleCount: 2))
        XCTAssertTrue(r.policy.rules.allSatisfy { $0.groupID == "g1" })
    }

    func testLSRulesWithoutParserOrForBlocklistWithAllowFails() async throws {
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)) }
        let u = try makeUpdater(lsrules: nil)
        try await u.add(config(kind: .ruleGroup))
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed(let m) = r.outcome else { return XCTFail() }
        XCTAssertTrue(m.contains("parser"), m)
        // Domain list for a rule group is rejected too.
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        clock.advance(100_000)
        let r2 = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed = r2.outcome else { return XCTFail() }
        // Blocklist kind with allow rules in .lsrules
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p: LSRulesParser = { _, g in
            var a = Rule(id: "x", action: .allow, destination: Destination(.domain, "a.example"))
            a.groupID = g
            return [a]
        }
        let u2 = try makeUpdater(lsrules: p)
        try await u2.add(config(kind: .blocklist))
        StubProtocol.reset { _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8)) }
        let r3 = try await u2.update(id: "s1", policy: emptyPolicy())
        guard case .failed(let m3) = r3.outcome else { return XCTFail() }
        XCTAssertTrue(m3.contains("deny-only"), m3)
    }

    func testContentSniffing() throws {
        XCTAssertEqual(try ContentSniffer.detect(Data("a.example.com\n".utf8), contentType: "text/plain; charset=utf-8"), .domainList)
        XCTAssertEqual(try ContentSniffer.detect(Data(" {\"rules\":[]}".utf8), contentType: "text/plain"), .lsrules)
        XCTAssertThrowsError(try ContentSniffer.detect(Data("<html>".utf8), contentType: "text/plain"))
        XCTAssertThrowsError(try ContentSniffer.detect(Data("a".utf8), contentType: "text/html"))
        XCTAssertThrowsError(try ContentSniffer.detect(Data([0x61, 0, 0x62]), contentType: nil))
        XCTAssertThrowsError(try ContentSniffer.detect(Data(), contentType: nil))
    }

    func testUnexpected304WithoutValidatorsIsAnError() async throws {
        StubProtocol.reset { _ in .init(status: 304) }
        let u = try makeUpdater()
        try await u.add(config())
        let r = try await u.update(id: "s1", policy: emptyPolicy())
        guard case .failed = r.outcome else { return XCTFail() }
    }

    func testFetcherRefusesHTTPDirectly() async throws {
        let f = HTTPSFetcher(protocolClasses: [StubProtocol.self])
        do {
            _ = try await f.fetch(FetchRequest(url: URL(string: "http://x.example.com/a")!))
            XCTFail()
        } catch { XCTAssertEqual(error as? FetchError, .insecureURL("http://x.example.com/a")) }
        XCTAssertTrue(StubProtocol.seen.allSatisfy { $0.url?.scheme != "http" })
    }

    func testDisabledSubscriptionIsSkippedAndRemovalCleansUp() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        _ = try await u.update(id: "s1", policy: emptyPolicy())
        try await u.setActive(id: "s1", false)
        let r = try await u.update(id: "s1", policy: emptyPolicy(), force: true)
        XCTAssertEqual(r.outcome, .skipped)
        XCTAssertEqual(r.status.phase, .disabled)
        try await u.remove(id: "s1")
        let st = try await u.statuses()
        XCTAssertTrue(st.isEmpty)
        XCTAssertNil(try SubscriptionStore(directory: dir).loadLastGood(id: "s1"))
        XCTAssertThrowsError(try SubscriptionStore(directory: dir.appendingPathComponent("missing")))
    }

    func testUpdateDueRunsAllDueSubscriptions() async throws {
        StubProtocol.reset { _ in self.text("ads.example.com\n") }
        let u = try makeUpdater()
        try await u.add(config())
        var c2 = config()
        c2.id = "s2"
        c2.groupID = "g2"
        try await u.add(c2)
        var p = emptyPolicy()
        p.groups!.append(RuleGroup(id: "g2", enabled: true, isBlocklist: true))
        let (policy, results) = try await u.updateDue(policy: p)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(policy.rules.count, 2)
    }
}
