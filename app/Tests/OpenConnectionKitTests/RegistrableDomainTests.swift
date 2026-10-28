import XCTest
import TrafficStats
@testable import OpenConnectionKit

// MARK: registrable domain

final class RegistrableDomainTests: XCTestCase {
    func testPublicSuffixListWhenLoadedAndNoGuessWithout() throws {
        RegistrableDomain.use(nil)
        XCTAssertNil(RegistrableDomain.of("www.bbc.co.uk"), "without the list nothing is guessed: the last two labels would be co.uk")
        XCTAssertNil(RegistrableDomain.of("203.0.113.5"))
        XCTAssertNil(RegistrableDomain.of("localhost"))
        let list = try XCTUnwrap(PublicSuffixList.bundled, "the pinned list loads in tests")
        RegistrableDomain.use(list)
        defer { RegistrableDomain.use(nil) }
        XCTAssertEqual(RegistrableDomain.of("www.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(RegistrableDomain.of("a.b.example.com"), "example.com")
        XCTAssertNil(RegistrableDomain.of("co.uk"))
        XCTAssertTrue(RegistrableDomain.usesPublicSuffixList)
        XCTAssertEqual(AlertRuleBuilder.registrableDomain("api.shop.example.co.uk"), "example.co.uk")
        let request = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "203.0.113.1", remotePort: 443, verifiedHostnames: ["www.bbc.co.uk"])
        XCTAssertTrue(AlertRuleBuilder.tokens(for: request).contains { $0.title == "Only domain bbc.co.uk" })
        let c = MonitorConnection(id: "1", processPath: "/bin/x", host: "news.bbc.co.uk", remoteAddress: "203.0.113.1", firstSeen: Date())
        XCTAssertEqual(c.domain, "bbc.co.uk")
        XCTAssertEqual(MonitorAggregator.rows([c], hierarchy: .domain).first?.title, "bbc.co.uk")
    }
}
