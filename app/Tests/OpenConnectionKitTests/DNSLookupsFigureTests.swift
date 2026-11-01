@testable import OpenConnectionKit
import Foundation
import Testing

/// BUG-ACT-07: the DNS Lookups widget shows the proxy's query count and says "not available" only without one.
struct DNSLookupsFigureTests {
    @Test("the count is shown when the proxy reports one")
    func countIsShownWhenTheProxyReportsOne() {
        #expect(DNSLookupsFigure.text(queryCount: 143) == 143.formatted())
        #expect(DNSLookupsFigure.text(queryCount: 0) == 0.formatted())
        #expect(DNSLookupsFigure.text(queryCount: nil) == nil)
    }
}
