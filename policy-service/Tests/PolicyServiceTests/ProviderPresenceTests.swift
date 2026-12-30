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
        let presence = ProviderPresence(changes: nil, systemNamesOutdated: { calls.count.withLock { $0 += 1 } })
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

    /// The new engine's connection is there before the old one ends. The app must not see the old settings come back, or none at all.
    @Test("the settings in use are the newest proxy connection's, from its first report until it ends")
    func theSettingsInUseAreTheNewestConnections() {
        let presence = ProviderPresence(changes: nil)
        let (old, new) = (UUID(), UUID())
        presence.runs(settings: "a", on: old)
        #expect(presence.dnsProxySettingsFingerprint == nil, "a connection that is not the proxy's tells nothing")
        presence.saw(.dnsProxy, on: old)
        presence.runs(settings: "a", on: old)
        #expect(presence.dnsProxySettingsFingerprint == "a")
        presence.saw(.dnsProxy, on: new)
        #expect(presence.dnsProxySettingsFingerprint == "a", "the new one has not said")
        presence.runs(settings: "b", on: new)
        presence.runs(settings: "a", on: old)
        #expect(presence.dnsProxySettingsFingerprint == "b", "a late report of the old engine changes nothing")
        presence.runs(settings: String(repeating: "c", count: 129), on: new)
        #expect(presence.dnsProxySettingsFingerprint == "b")
        presence.ended(old)
        #expect(presence.dnsProxySettingsFingerprint == "b")
        presence.ended(new)
        #expect(presence.dnsProxySettingsFingerprint == nil)
    }

    /// macOS would answer with the old "blocked" for up to a minute, for every program.
    @Test("macOS is told to forget its names when the proxy moved on to changed rules, not with every report")
    func changedRulesOutdateTheSystemsNames() {
        let calls = Calls()
        let presence = ProviderPresence(changes: nil, systemNamesOutdated: { calls.count.withLock { $0 += 1 } })
        func told(after revision: String?) -> Int {
            presence.follows(blockingRevision: revision)
            return calls.count.withLock { $0 }
        }
        #expect(told(after: nil) == 0, "an older proxy does not say")
        #expect(told(after: "one") == 0, "the first rules it goes by; its coming on is told apart")
        #expect(told(after: "one") == 0)
        #expect(told(after: "two") == 1)
        #expect(told(after: nil) == 1)
        #expect(told(after: "two") == 1)
        #expect(told(after: String(repeating: "x", count: 129)) == 1, "no revision of this service")
    }
}
