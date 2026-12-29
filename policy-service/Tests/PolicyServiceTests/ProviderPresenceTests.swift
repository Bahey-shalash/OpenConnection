import Foundation
import Synchronization
import Testing

@testable import PolicyService

struct ProviderPresenceTests {
    private final class Calls: Sendable { let count = Mutex(0) }

    /// The daemon empties macOS's name cache on this, so it has to come once per start of the proxy and not for each lookup.
    @Test("the DNS proxy coming on is told once, and again after it was gone; the filter is not")
    func theDNSProxyComingOnIsToldOnce() {
        let calls = Calls()
        let presence = ProviderPresence(changes: nil, dnsProxyConnected: { calls.count.withLock { $0 += 1 } })
        let (filter, first, second) = (UUID(), UUID(), UUID())
        presence.saw(.filter, on: filter)
        #expect(calls.count.withLock { $0 } == 0)
        presence.saw(.dnsProxy, on: first)
        presence.saw(.dnsProxy, on: first)
        presence.saw(.dnsProxy, on: second)
        #expect(calls.count.withLock { $0 } == 1)
        presence.ended(first)
        presence.ended(second)
        presence.saw(.dnsProxy, on: UUID())
        #expect(calls.count.withLock { $0 } == 2)
    }
}
