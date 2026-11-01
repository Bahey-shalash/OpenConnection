import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// What the service log passes on and what it keeps private.
struct ServiceLogTests {
    @Test("levels gate messages and the private detail never shares the message")
    func levelsGateMessagesAndPrivateDetailNeverSharesTheMessage() async throws {
        let log = ServiceLog(subsystem: "local.openconnection.test")
        let seen = GuardedValue<[(LogCategory, LogLevel, String, String?)]>([])
        log.setSink { c, l, m, d in seen.mutate { $0.append((c, l, m, d)) } }
        log.debug(.policy, "quiet")
        log.info(.policy, "quiet")
        log.notice(.policy, "heard")
        log.error(.policy, "heard too")
        #expect(seen.value.map(\.2) == ["heard", "heard too"], "default level is notice")
        log.setLevel(.debug, for: .policy)
        log.debug(.policy, "decision", detail: "/Applications/Secret.app -> 203.0.113.9")
        #expect(seen.value.last?.2 == "decision")
        #expect(seen.value.last?.3 == "/Applications/Secret.app -> 203.0.113.9")
        log.setLevel(.off, for: .policy)
        let count = seen.value.count
        log.error(.policy, "never")
        #expect(seen.value.count == count)
        #expect(LogRedaction.url("https://user:hunter2@lists.example.com:8443/path/list.txt?token=abc#frag") == "https://lists.example.com:8443")
        #expect(LogRedaction.url("not a url") == "<url>")
    }
}
