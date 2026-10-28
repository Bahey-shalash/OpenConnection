import XCTest

@testable import OpenConnectionKit

/// BUG-ACT-07: the DNS Lookups widget shows the proxy's query count and says "not available" only without one.
final class DNSLookupsFigureTests: XCTestCase {
    func testTheCountIsShownWhenTheProxyReportsOne() {
        XCTAssertEqual(DNSLookupsFigure.text(queryCount: 143), 143.formatted())
        XCTAssertEqual(DNSLookupsFigure.text(queryCount: 0), 0.formatted())
        XCTAssertNil(DNSLookupsFigure.text(queryCount: nil))
    }
}
