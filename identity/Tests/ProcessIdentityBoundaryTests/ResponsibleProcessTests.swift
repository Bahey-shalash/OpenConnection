import Foundation
import XCTest
import Darwin
@testable import ProcessIdentityBoundary

final class ResponsibleProcessTests: XCTestCase {
    /// Fixture token in the documented audit_token_t word order (auid, euid, egid, ruid, rgid, pid, asid, pidversion); asserted through libbsm below.
    static func token(pid: Int32, version: UInt32 = 1, euid: UInt32 = 501, asid: UInt32 = 100008) -> Data {
        let words: [UInt32] = [euid, euid, 20, euid, 20, UInt32(pid), asid, version]
        return words.withUnsafeBufferPointer { Data(buffer: $0) }
    }
    static func identity(_ token: Data, path: String? = "/Applications/App.app/Contents/MacOS/App") throws -> ResolvedProcessIdentity {
        ResolvedProcessIdentity(
            subject: try AuditProcessIdentity.inspectToken(token), executablePath: path, codeIdentifier: nil, teamIdentifier: nil,
            codeDirectoryHash: nil, dynamicCodeStatus: nil,
            signature: SignatureAssessment(
                validity: .unknown, validationStatus: 0, developerTrust: .notEvaluated, metadataStatus: 0, metadataValidatedAgainstRunningCode: false),
            resolvedAt: Date(), limitations: [])
    }
    /// Child 200 owned by responsible 100; both alive; the parent started first.
    static func env(
        responsible: Int32? = 100, starts: @escaping @Sendable (Int32, Int) -> UInt64? = { pid, _ in pid == 100 ? 1_000 : 2_000 },
        tokenFor: @escaping @Sendable (Int32) -> Data? = { token(pid: $0, version: 7) },
        alive: @escaping @Sendable (Data) -> Bool = { _ in true },
        resolve: (@Sendable (Data) -> ResolvedProcessIdentity?)? = nil
    ) -> ResponsibleProcess.Environment {
        let counter = Counter()
        return ResponsibleProcess.Environment(
            responsiblePID: { _ in responsible }, auditToken: tokenFor,
            startMicros: { starts($0, counter.next($0)) }, isAlive: alive,
            resolve: resolve ?? { try? identity($0, path: "/Applications/Parent.app/Contents/MacOS/Parent") })
    }
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var seen: [Int32: Int] = [:]
        func next(_ pid: Int32) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let n = seen[pid, default: 0]
            seen[pid] = n + 1
            return n
        }
    }
    func lookup(_ env: ResponsibleProcess.Environment, childPID: Int32 = 200) throws -> ResolvedProcessIdentity? {
        ResponsibleProcess.identity(forAuditToken: Self.token(pid: childPID), environment: env)
    }

    func testFixtureTokenMatchesLibbsmLayout() throws {
        let s = try AuditProcessIdentity.inspectToken(Self.token(pid: 321, version: 9, euid: 77, asid: 5))
        XCTAssertEqual([s.pid, Int32(s.pidVersion), Int32(s.effectiveUserID), Int32(s.auditSessionID)], [321, 9, 77, 5])
    }
    func testResponsibleParentIsResolved() throws {
        let found = try XCTUnwrap(try lookup(Self.env()))
        XCTAssertEqual(found.subject.pid, 100)
        XCTAssertEqual(found.subject.pidVersion, 7)
    }
    func testLaunchdSelfAndMissingResponsibleAreIgnored() throws {
        for responsible: Int32? in [nil, 0, 1, 200, -1] { XCTAssertNil(try lookup(Self.env(responsible: responsible)), "\(String(describing: responsible))") }
    }
    func testRecycledResponsiblePIDStartedAfterChildIsRejected() throws {
        XCTAssertNil(try lookup(Self.env(starts: { pid, _ in pid == 100 ? 3_000 : 2_000 })))
    }
    func testResponsibleInstanceChangingDuringLookupIsRejected() throws {
        // Second start-time read of the responsible pid differs: the pid was reused while the token was being read.
        XCTAssertNil(try lookup(Self.env(starts: { pid, n in pid == 100 ? (n == 0 ? 1_000 : 1_500) : 2_000 })))
        XCTAssertNil(try lookup(Self.env(starts: { pid, n in pid == 200 ? (n == 0 ? 2_000 : 2_500) : 1_000 })))
    }
    func testMissingStartTimesOrTokensAreRejected() throws {
        XCTAssertNil(try lookup(Self.env(starts: { _, _ in nil })))
        XCTAssertNil(try lookup(Self.env(tokenFor: { _ in nil })))
        XCTAssertNil(try lookup(Self.env(tokenFor: { _ in Data([1, 2, 3]) })))
        XCTAssertNil(try lookup(Self.env(tokenFor: { _ in Self.token(pid: 555) })), "token for a different pid than the kernel reported")
    }
    func testDeadChildOrDeadResponsibleTokenIsRejected() throws {
        XCTAssertNil(try lookup(Self.env(alive: { _ in false })))
        let childToken = Self.token(pid: 200)
        XCTAssertNil(try lookup(Self.env(alive: { $0 == childToken })), "responsible token no longer names a live process")
        XCTAssertNil(try lookup(Self.env(alive: { $0 != childToken })), "socket owner token no longer names a live process")
    }
    func testSecurityResolutionFailureOrMismatchedSubjectIsRejected() throws {
        XCTAssertNil(try lookup(Self.env(resolve: { _ in nil })))
        XCTAssertNil(
            try lookup(Self.env(resolve: { _ in try? Self.identity(Self.token(pid: 100, version: 8)) })), "pid version differs from the token that was read")
        XCTAssertNil(try lookup(Self.env(resolve: { _ in try? Self.identity(Self.token(pid: 101, version: 7)) })))
    }
    func testResponsibilityChangingDuringLookupIsRejected() throws {
        let calls = Counter()
        let base = Self.env()
        let changing = ResponsibleProcess.Environment(
            responsiblePID: { pid in calls.next(0) == 0 ? 100 : 102 }, auditToken: base.auditToken, startMicros: base.startMicros,
            isAlive: base.isAlive, resolve: base.resolve)
        XCTAssertNil(try lookup(changing))
    }

    /// Live: whatever the responsible process of the test runner is (Xcode, a terminal, launchd), the answer is a coherent identity or nil.
    func testLiveResponsibleLookupOfThisProcessIsValidOrNil() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let me = try AuditProcessIdentity.inspectToken(token)
        let rawPID = ResponsibleProcess.Environment.live.responsiblePID(me.pid)
        print("Live responsible pid of \(me.pid): \(String(describing: rawPID))")
        if let found = ResponsibleProcess.identity(forAuditToken: token) {
            XCTAssertGreaterThan(found.subject.pid, 1)
            XCTAssertNotEqual(found.subject.pid, me.pid)
            XCTAssertEqual(found.subject.pid, rawPID)
            XCTAssertNotNil(found.executablePath)
            print("Live responsible: pid \(found.subject.pid) \(found.executablePath ?? "nil")")
        }
        // Own audit token through the task-name-port route equals the task_info route.
        let viaPID = try XCTUnwrap(ResponsibleProcess.Environment.live.auditToken(me.pid))
        XCTAssertEqual(viaPID, token)
        XCTAssertNotNil(ResponsibleProcess.Environment.live.startMicros(me.pid))
        XCTAssertNil(ResponsibleProcess.Environment.live.auditToken(-5))
        XCTAssertNil(ResponsibleProcess.identity(forAuditToken: Data([1, 2, 3])))
    }
}
