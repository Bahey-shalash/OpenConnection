import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// The decision logic of `ResponsibleProcess`, over scripted kernel lookups. The live lookups are in `ResponsibleProcessIntegrationTests`.
struct ResponsibleProcessTests {
    private typealias Fakes = ResponsibleProcessFakes

    private func lookup(_ env: ResponsibleProcess.Environment, childPID: Int32 = 200) -> ResolvedProcessIdentity? {
        ResponsibleProcess.identity(forAuditToken: Fakes.token(pid: childPID), environment: env)
    }

    @Test("the fixture token matches the libbsm layout")
    func fixtureTokenMatchesLibbsmLayout() throws {
        let s = try AuditProcessIdentity.inspectToken(Fakes.token(pid: 321, version: 9, euid: 77, asid: 5))
        #expect([s.pid, Int32(s.pidVersion), Int32(s.effectiveUserID), Int32(s.auditSessionID)] == [321, 9, 77, 5])
    }

    @Test("the responsible parent is resolved")
    func responsibleParentIsResolved() throws {
        let found = try #require(lookup(Fakes.environment()))
        #expect(found.subject.pid == 100)
        #expect(found.subject.pidVersion == 7)
    }

    @Test("launchd, the process itself and a missing responsible are ignored", arguments: [nil, 0, 1, 200, -1] as [Int32?])
    func launchdSelfAndMissingResponsibleAreIgnored(responsible: Int32?) {
        #expect(lookup(Fakes.environment(responsible: responsible)) == nil, "\(String(describing: responsible))")
    }

    @Test("a recycled responsible pid that started after the child is rejected")
    func recycledResponsiblePIDStartedAfterChildIsRejected() {
        #expect(lookup(Fakes.environment(starts: { pid, _ in pid == 100 ? 3_000 : 2_000 })) == nil)
    }

    @Test("a responsible instance that changes during the lookup is rejected")
    func responsibleInstanceChangingDuringLookupIsRejected() {
        // Second start-time read of the responsible pid differs: the pid was reused while the token was being read.
        #expect(lookup(Fakes.environment(starts: { pid, n in pid == 100 ? (n == 0 ? 1_000 : 1_500) : 2_000 })) == nil)
        #expect(lookup(Fakes.environment(starts: { pid, n in pid == 200 ? (n == 0 ? 2_000 : 2_500) : 1_000 })) == nil)
    }

    @Test("missing start times or tokens are rejected")
    func missingStartTimesOrTokensAreRejected() {
        #expect(lookup(Fakes.environment(starts: { _, _ in nil })) == nil)
        #expect(lookup(Fakes.environment(tokenFor: { _ in nil })) == nil)
        #expect(lookup(Fakes.environment(tokenFor: { _ in Data([1, 2, 3]) })) == nil)
        #expect(lookup(Fakes.environment(tokenFor: { _ in Fakes.token(pid: 555) })) == nil, "token for a different pid than the kernel reported")
    }

    @Test("a dead child or a dead responsible process is rejected")
    func deadChildOrDeadResponsibleIsRejected() {
        #expect(lookup(Fakes.environment(alive: { _ in false })) == nil)
        let childToken = Fakes.token(pid: 200)
        #expect(lookup(Fakes.environment(alive: { $0 == childToken })) == nil, "responsible token no longer names a live process")
        #expect(lookup(Fakes.environment(alive: { $0 != childToken })) == nil, "socket owner token no longer names a live process")
    }

    @Test("a Security failure or a mismatched subject is rejected")
    func securityFailureOrMismatchedSubjectIsRejected() {
        #expect(lookup(Fakes.environment(resolve: { _ in nil })) == nil)
        #expect(
            lookup(Fakes.environment(resolve: { _ in try? Fakes.identity(Fakes.token(pid: 100, version: 8)) })) == nil,
            "pid version differs from the token that was read")
        #expect(lookup(Fakes.environment(resolve: { _ in try? Fakes.identity(Fakes.token(pid: 101, version: 7)) })) == nil)
    }

    @Test("a responsibility that changes during the lookup is rejected")
    func responsibilityChangingDuringLookupIsRejected() {
        let calls = Fakes.Counter()
        let base = Fakes.environment()
        let changing = ResponsibleProcess.Environment(
            responsiblePID: { _ in calls.next(0) == 0 ? 100 : 102 }, auditToken: base.auditToken, startMicros: base.startMicros,
            isAlive: base.isAlive, resolve: base.resolve)
        #expect(lookup(changing) == nil)
    }

    @Test("the kernel environment resolves through the injected resolver")
    func kernelEnvironmentResolvesThroughTheInjectedResolver() {
        struct Failing: ProcessIdentityResolving {
            func resolve(auditToken: Data) throws(IdentityResolutionError) -> ResolvedProcessIdentity { throw .guestLookupFailed(7) }
        }
        let own = AuditTokenFixtures.synthetic(pid: 4242)
        #expect(ResponsibleProcess.Environment.kernel(resolver: Failing()).resolve(own) == nil)
        let fake = FakeCodeSigning()
        let resolved = ResponsibleProcess.Environment.kernel(resolver: ProcessIdentityResolver(inspector: fake, clock: ManualClock()))
        fake.register(.apple(identifier: "com.apple.fake"), auditToken: own)
        #expect(resolved.resolve(own)?.codeIdentifier == "com.apple.fake")
    }
}
