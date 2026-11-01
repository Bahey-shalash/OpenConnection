import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// End to end on the live code-signing adapter: this process, and a child that has really exited.
@Suite(.tags(.integration))
struct AuditTokenLivenessIntegrationTests {
    /// End to end on the live code-signing adapter: this process, and a child that has really exited.
    @Test("the liveness check sees this process and an ended one")
    func auditTokenLivenessSeesOwnProcessAndAnEndedOne() throws {
        let checker = AuditTokenLiveness(codeSigning: SecurityCodeSigning.shared)
        let own = try AuditProcessIdentity.currentProcessAuditToken()
        #expect(checker.isAlive(instanceID: "audit-token:" + own.base64EncodedString()) == true)
        // A child that has exited: same token layout, its pid and pid version. The kernel no longer resolves it.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        var words = [UInt32](repeating: 0, count: 8)
        _ = words.withUnsafeMutableBytes { own.copyBytes(to: $0) }
        words[5] = UInt32(child.processIdentifier)
        words[7] = 1
        let ended = Data(bytes: words, count: 32)
        #expect(checker.isAlive(instanceID: "audit-token:" + ended.base64EncodedString()) == false)
        // The same pid with this process's pid version is not alive either: no pid-only matching.
        var reused = [UInt32](repeating: 0, count: 8)
        _ = reused.withUnsafeMutableBytes { own.copyBytes(to: $0) }
        reused[7] = reused[7] &+ 17
        #expect(checker.isAlive(instanceID: "audit-token:" + Data(bytes: reused, count: 32).base64EncodedString()) == false)
        // Unusable identities are unknown, never "ended".
        #expect(checker.isAlive(instanceID: "pid-1234") == nil)
        #expect(checker.isAlive(instanceID: "audit-token:not-base64!") == nil)
        #expect(checker.isAlive(instanceID: "audit-token:" + Data(count: 5).base64EncodedString()) == nil)
    }
}
