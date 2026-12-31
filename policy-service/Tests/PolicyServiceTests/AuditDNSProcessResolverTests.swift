import Foundation
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Testing

@testable import PolicyService

/// Who asked for a name, as the DNS log says it.
struct AuditDNSProcessResolverTests {
    private let signing = FakeCodeSigning()
    private let clock = ManualClock()

    /// The regression this exists for: the log hears of a lookup up to two seconds later. `curl` was gone by then, its entry belonged to
    /// nobody, and nobody was shown it.
    @Test("a program that has ended keeps its name and its user in the log")
    func aProgramThatHasEndedKeepsItsNameAndItsUser() {
        let identity = RememberingIdentityResolver(checking: ProcessIdentityResolver(inspector: signing, clock: clock), kernel: signing, clock: clock)
        let token = AuditTokenFixtures.synthetic(pid: 640, userID: 501)
        signing.register(.unsigned(path: "/usr/bin/curl"), auditToken: token)
        // The question whether the name is blocked comes while the program waits for the answer.
        _ = try? identity.resolve(auditToken: token)
        signing.end(auditToken: token)
        let log = AuditDNSProcessResolver(identity: identity, clock: clock)
        #expect(log.resolve(token) == DNSProcessInfo(path: "/usr/bin/curl", userID: 501))
    }

    @Test("a program nobody had seen before it ended is still its user's")
    func aProgramNobodyHadSeenIsStillItsUsers() {
        let log = AuditDNSProcessResolver(identity: ProcessIdentityResolver(inspector: signing, clock: clock), clock: clock)
        #expect(log.resolve(AuditTokenFixtures.synthetic(pid: 641, userID: 501)) == DNSProcessInfo(path: nil, userID: 501))
        #expect(log.resolve(Data([1, 2, 3])) == nil, "a malformed token is no process")
        #expect(log.resolve(AuditTokenFixtures.synthetic(pid: 0)) == nil, "nor is one without a process")
    }
}
