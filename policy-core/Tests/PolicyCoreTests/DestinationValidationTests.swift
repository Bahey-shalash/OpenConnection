import Foundation
import XCTest
@testable import PolicyCore

/// The checks an editor makes before a rule exists (SRP-MDL-05, SRP-CFG-06): `PolicyValidator.isValid(_:)` for a destination and
/// `HostnameNormalizer.asciiName` for a name a setting takes verbatim.
final class DestinationValidationTests: XCTestCase {
    func testADestinationIsValidWhenAnEngineAcceptsARuleWithIt() {
        let cases: [(Destination, Bool)] = [
            (Destination(.host, "api.example.com"), true), (Destination(.host, "bad host"), false), (Destination(.domain, "example.com"), true),
            (Destination(.domain, "-bad.example"), false), (Destination(.ip, "203.0.113.5"), true), (Destination(.ip, "203.0.113"), false),
            (Destination(.cidr, "10.0.0.0/8"), true), (Destination(.cidr, "10.0.0.0/33"), false), (Destination(.cidr, "10.0.0.0"), false),
            (Destination(.localNetwork), true), (Destination(.host), false)
        ]
        for (destination, valid) in cases {
            XCTAssertEqual(PolicyValidator.isValid(destination), valid, "\(destination.kind) \(destination.value ?? "")")
            let engine = try? PolicyEngine(policy: Policy(rules: [Rule(id: "r", action: .allow, destination: destination)]))
            XCTAssertEqual(engine != nil, valid, "\(destination.kind) \(destination.value ?? "")")
        }
    }

    func testAListIsOneEndpoint() {
        var hosts = Destination(.host)
        hosts.values = ["a.example.com", "b.example.com"]
        XCTAssertTrue(PolicyValidator.isValid(hosts))
        hosts.values = ["a.example.com", "bad host"]
        XCTAssertFalse(PolicyValidator.isValid(hosts))
        var addresses = Destination(.ip)
        addresses.values = ["203.0.113.5", "198.51.100.0/24"]
        XCTAssertTrue(PolicyValidator.isValid(addresses))
        var ranges = Destination(.cidr)
        ranges.values = ["10.0.0.0/8", "172.16.0.0/12"]
        XCTAssertFalse(PolicyValidator.isValid(ranges), "an IP range takes a single value")
        var both = Destination(.host, "a.example.com")
        both.values = ["b.example.com"]
        XCTAssertFalse(PolicyValidator.isValid(both))
    }

    func testAnASCIINameIsKeptVerbatimAndAnythingElseIsRefused() {
        XCTAssertEqual(HostnameNormalizer.asciiName("Corp.Example.com."), "corp.example.com")
        XCTAssertEqual(HostnameNormalizer.asciiName("  lan\t"), "lan", "a single label is a name")
        XCTAssertEqual(HostnameNormalizer.asciiName("_srv.local"), "_srv.local")
        XCTAssertEqual(HostnameNormalizer.asciiName("xn--bcher-kva.de"), "xn--bcher-kva.de")
        XCTAssertEqual(HostnameNormalizer.asciiName(String(repeating: "a", count: 63) + ".com"), String(repeating: "a", count: 63) + ".com")
        let refused = [
            "", ".", "bad domain!", "-x.com", "x-.com", "a..b", "a.b..", String(repeating: "a", count: 64) + ".com", "bücher.de", "bücher.de.",
            "ｅxample.com", "example\u{3002}com", "a b.com", "x@y.com"
        ]
        for text in refused { XCTAssertNil(HostnameNormalizer.asciiName(text), text) }
        XCTAssertNil(HostnameNormalizer.asciiName(Array(repeating: String(repeating: "a", count: 63), count: 4).joined(separator: ".")), "255 bytes")
    }
}
