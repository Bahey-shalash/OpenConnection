import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Security
import Testing

@testable import ProcessIdentityBoundary

/// A remembered answer must never outlive what it was made from: `fake.lookedUpTokens` counts the full checks behind the answers.
struct RememberingIdentityResolverTests {
    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private let clock = ManualClock()
    private let resolver: RememberingIdentityResolver
    private var app = FakeCode.developer(identifier: "org.example.app", team: "ABCDE12345")

    init() {
        resolver = RememberingIdentityResolver(
            checking: ProcessIdentityResolver(inspector: fake, clock: clock), kernel: fake, timeToLive: 60, capacity: 4, clock: clock)
        app.dynamicStatus = 0x1_0000
        fake.register(app, auditToken: token)
    }

    private var fullChecks: Int { fake.lookedUpTokens.count }

    @Test("it meets the resolving contract, also when it answers from memory")
    func meetsTheResolvingContract() {
        for _ in 0..<2 { #expect(throws: Never.self) { try ProcessIdentityResolvingContract.verify(resolver, auditToken: token) } }
    }

    @Test("an unchanged program is checked once")
    func unchangedProgramIsCheckedOnce() throws {
        let first = try resolver.resolve(auditToken: token)
        for _ in 0..<10 {
            let next = try resolver.resolve(auditToken: token)
            #expect(next.teamIdentifier == "ABCDE12345" && next.subject == first.subject && next.signature.developerTrust == .trusted)
        }
        #expect(fullChecks == 1)
    }

    @Test("code the kernel no longer calls valid is checked again and loses its identity")
    func codeTheKernelNoLongerCallsValidIsCheckedAgain() throws {
        _ = try resolver.resolve(auditToken: token)
        fake.register(app.failing(with: errSecCSSignatureFailed), auditToken: token)
        for _ in 0..<2 {
            let identity = try resolver.resolve(auditToken: token)
            #expect(identity.signature.validity == .invalid)
            #expect(!identity.signature.metadataValidatedAgainstRunningCode)
        }
        #expect(fullChecks == 3, "an answer that failed is never remembered")
    }

    @Test("a changed code flag, such as a debugger, and a moved executable are checked again")
    func changedFlagAndMovedExecutableAreCheckedAgain() throws {
        _ = try resolver.resolve(auditToken: token)
        var changed = app
        changed.dynamicStatus = 0x1001_0000
        fake.register(changed, auditToken: token)
        _ = try resolver.resolve(auditToken: token)
        #expect(fullChecks == 2)
        changed.executablePath = "/fake/moved"
        fake.register(changed, auditToken: token)
        #expect(try resolver.resolve(auditToken: token).executablePath == "/fake/moved")
        #expect(fullChecks == 3)
    }

    @Test("a process that ended is not answered from memory")
    func processThatEndedIsNotAnsweredFromMemory() throws {
        _ = try resolver.resolve(auditToken: token)
        fake.end(auditToken: token)
        #expect(throws: IdentityResolutionError.guestLookupFailed(FakeCodeSigning.noSuchCode)) { try resolver.resolve(auditToken: token) }
    }

    @Test("the path of a process outlives its file, for exactly that process, and ended processes make room")
    func pathOfAProcessOutlivesItsFile() throws {
        var app = app
        app.executablePath = "/fake/app"
        fake.register(app, auditToken: token)
        _ = try resolver.resolve(auditToken: token)
        fake.failLookup(auditToken: token, with: 100_002)
        #expect(resolver.lastKnownPath(auditToken: token) == "/fake/app")
        #expect(resolver.lastKnownPath(auditToken: AuditTokenFixtures.synthetic(pid: 4242, pidVersion: 2)) == nil)
        for pid in 0..<15 {
            let other = AuditTokenFixtures.synthetic(pid: Int32(100 + pid))
            fake.register(app, auditToken: other)
            _ = try resolver.resolve(auditToken: other)
            fake.end(auditToken: other)
        }
        let last = AuditTokenFixtures.synthetic(pid: 200)
        fake.register(app, auditToken: last)
        _ = try resolver.resolve(auditToken: last)
        #expect(resolver.lastKnownPath(auditToken: AuditTokenFixtures.synthetic(pid: 100)) == nil)
        #expect(resolver.lastKnownPath(auditToken: token) == "/fake/app", "it still runs")
    }

    @Test("another program in the same process, or a reused pid, is another instance")
    func anotherProgramWithTheSamePidIsAnotherInstance() throws {
        _ = try resolver.resolve(auditToken: token)
        let next = AuditTokenFixtures.synthetic(pid: 4242, pidVersion: 2)
        fake.register(.developer(identifier: "org.example.other", team: "ZZZZZ99999"), auditToken: next)
        #expect(try resolver.resolve(auditToken: next).teamIdentifier == "ZZZZZ99999")
        #expect(try resolver.resolve(auditToken: token).teamIdentifier == "ABCDE12345")
    }

    @Test("an answer is used for a minute, and not at all after the clock was set back")
    func answerIsUsedForAMinute() throws {
        _ = try resolver.resolve(auditToken: token)
        clock.advance(by: 59)
        _ = try resolver.resolve(auditToken: token)
        #expect(fullChecks == 1)
        clock.advance(by: 1)
        _ = try resolver.resolve(auditToken: token)
        #expect(fullChecks == 2)
        clock.advance(by: -3600)
        _ = try resolver.resolve(auditToken: token)
        #expect(fullChecks == 3)
    }

    @Test("it remembers a bounded number of programs")
    func remembersABoundedNumberOfPrograms() throws {
        let tokens = (0..<5).map { AuditTokenFixtures.synthetic(pid: Int32(100 + $0)) }
        for token in tokens {
            fake.register(app, auditToken: token)
            _ = try resolver.resolve(auditToken: token)
        }
        _ = try resolver.resolve(auditToken: tokens[4])
        #expect(fullChecks == 5, "the newest is remembered")
        _ = try resolver.resolve(auditToken: tokens[0])
        #expect(fullChecks == 6, "the first made room")
    }
}
