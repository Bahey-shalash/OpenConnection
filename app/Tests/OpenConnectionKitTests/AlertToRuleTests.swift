import XCTest
import TrafficStats
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire

// MARK: alert to rule

@MainActor final class AlertToRuleTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }
    func testScopeChoicesSetEndpointPortsAndProtocol() throws {
        let req = sampleRequest()
        func rule(_ scope: AlertScopeKind, _ detail: PortDetail) throws -> Rule {
            var ch = AlertChoice()
            ch.lifetime = .forever
            ch.scope = scope
            ch.portDetail = detail
            return try XCTUnwrap(AlertRuleBuilder.rule(for: req, action: .allow, choice: ch, activeProfileID: nil, now: Date()))
        }
        let host = try rule(.host, .anyPortAndProtocol)
        XCTAssertEqual(host.destination?.value, "files.example.org")
        XCTAssertNil(host.ports)
        XCTAssertNil(host.transport)
        let hostPort = try rule(.host, .specificPortAndProtocol)
        XCTAssertEqual(RuleDraft.formatPorts(hostPort.ports), "443")
        XCTAssertEqual(hostPort.transport, .tcp)
        let portOnly = try rule(.port, .specificPortAndProtocol)
        XCTAssertNil(portOnly.destination)
        XCTAssertEqual(RuleDraft.formatPorts(portOnly.ports), "443")
        let any = try rule(.anyServer, .anyPortAndProtocol)
        XCTAssertNil(any.destination)
        XCTAssertNil(any.ports)
        let domain = try rule(.domain, .anyPortAndProtocol)
        XCTAssertEqual(domain.destination?.kind, .domain)
        XCTAssertEqual(domain.destination?.value, "example.org", "wildcarding chooses the registrable domain")
    }
    func testSubnetWildcardingUsesTheAddressNetwork() {
        XCTAssertEqual(AlertRuleBuilder.subnet(of: "203.0.113.7"), "203.0.113.0/24")
    }
    func testAutomaticConfirmationIsUnapprovedAndShortLived() {
        var ch = AlertChoice()
        ch.lifetime = .forever
        XCTAssertFalse(AlertRuleBuilder.approval(for: ch, automatic: true, markNewRulesUnapproved: false))
        XCTAssertTrue(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: false))
        XCTAssertFalse(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true), "Forever with the switch on stays unapproved")
        ch.lifetime = .duration(600)
        XCTAssertTrue(AlertRuleBuilder.approval(for: ch, automatic: false, markNewRulesUnapproved: true))
    }
}
