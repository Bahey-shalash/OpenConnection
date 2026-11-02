import Testing

@testable import OpenConnectionKit

/// What a resolver is doing, as the DNS pane shows it: the first one answers while the proxy encrypts and the second waits.
struct ResolverStatusTests {
    @Test("the primary resolver is active and the secondary idle while encrypting, and both are inactive otherwise")
    func primaryResolverIsActiveAndTheSecondaryIdleWhileEncryptingAndBothAreInactiveOtherwise() {
        #expect(ResolverStatus.primary(encrypting: true) == .active)
        #expect(ResolverStatus.secondary(encrypting: true) == .idle)
        #expect(ResolverStatus.primary(encrypting: false) == .inactive)
        #expect(ResolverStatus.secondary(encrypting: false) == .inactive)
    }

    @Test("a status has its words and says whether it is live")
    func statusHasItsWordsAndSaysWhetherItIsLive() {
        #expect([ResolverStatus.active, .idle, .inactive].map(\.text) == ["Active", "Idle", "Inactive"])
        #expect([ResolverStatus.active, .idle, .inactive].map(\.isLive) == [true, true, false])
    }
}
