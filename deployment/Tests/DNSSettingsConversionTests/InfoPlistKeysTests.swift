import Foundation
import XCTest

/// Pins the Info.plist keys the extensions and the app read (invariants.md D61), the Network Extension provider classes and slots (D60),
/// and the build number (D59, K37, BUG-DEP-02).
final class InfoPlistKeysTests: XCTestCase {
    /// Pins invariants.md D60: the filter declares exactly the filter-data and DNS-proxy slots, each with its own class; the Mach service is
    /// under an App Group the filter declares; both classes carry the same `@objc` names in the platform sources.
    func testProviderSlotsClassesAndMachServiceGroup() throws {
        let filter = try GoldenFile.plist("Config/FilterInfo.plist")
        let network = try XCTUnwrap(filter["NetworkExtension"] as? [String: Any])
        let classes = try XCTUnwrap(network["NEProviderClasses"] as? [String: String])
        XCTAssertEqual(
            classes,
            [
                "com.apple.networkextension.filter-data": "OpenConnectionXPCFilterDataProvider",
                "com.apple.networkextension.dns-proxy": "OpenConnectionDNSProxyProvider"
            ])
        let machService = try XCTUnwrap(network["NEMachServiceName"] as? String)
        XCTAssertEqual(machService, "$(TeamIdentifierPrefix)local.openconnection.filter")
        let groups = try XCTUnwrap(GoldenFile.plist("Config/Filter.entitlements")["com.apple.security.application-groups"] as? [String])
        let withoutTeam = machService.replacingOccurrences(of: "$(TeamIdentifierPrefix)", with: "")
        XCTAssertTrue(groups.contains { withoutTeam.hasPrefix($0.replacingOccurrences(of: "$(TeamIdentifierPrefix)", with: "")) })
        XCTAssertTrue(try GoldenFile.repository("platform/XPCDecisionBridge.swift").contains("@objc(OpenConnectionXPCFilterDataProvider)"))
        XCTAssertTrue(try GoldenFile.repository("platform/DNSProxyProvider.swift").contains("@objc(OpenConnectionDNSProxyProvider)"))
    }

    /// Pins invariants.md D61: every Info.plist key that the filter, the Endpoint Security extension and the app read in their sources is
    /// present in the generated plist, with the values the Mach services and team pins need.
    func testKeysTheSourcesReadAreInTheGeneratedPlists() throws {
        let readers: [(source: String, plist: String)] = [
            ("platform/XPCDecisionBridge.swift", "Config/FilterInfo.plist"),
            ("platform/DNSProxyProvider.swift", "Config/FilterInfo.plist"),
            ("platform-es/XPCLifecycleSender.swift", "Config/EndpointSecurityInfo.plist"),
            ("app/Sources/OpenConnectionKit/Models/ServiceConnection.swift", "Config/AppInfo.plist")
        ]
        for reader in readers {
            let keys = GoldenFile.captures(#"forInfoDictionaryKey: "([A-Za-z]+)""#, in: try GoldenFile.repository(reader.source))
            XCTAssertFalse(keys.isEmpty, reader.source)
            let plist = try GoldenFile.plist(reader.plist)
            for key in keys {
                XCTAssertNotNil(plist[key], "\(reader.source) reads \(key), which \(reader.plist) does not declare")
            }
        }
        let filter = try GoldenFile.plist("Config/FilterInfo.plist")
        XCTAssertEqual(filter["OpenConnectionPolicyServiceName"] as? String, "local.openconnection.policy.provider")
        XCTAssertEqual(filter["OpenConnectionPolicyBundleIdentifier"] as? String, "local.openconnection.daemon")
        XCTAssertEqual(filter["OpenConnectionPolicyTeamIdentifier"] as? String, "$(OPENCONNECTION_TEAM_ID)")
        XCTAssertNotNil(filter["NSSystemExtensionUsageDescription"] as? String)
    }

    /// Pins invariants.md D61: the Endpoint Security extension names its lifecycle service and declares the two early-boot and reboot flags
    /// as false, and it has no provider-service key. The app reads its own signing team.
    func testEndpointSecurityAndAppKeys() throws {
        let endpointSecurity = try GoldenFile.plist("Config/EndpointSecurityInfo.plist")
        XCTAssertEqual(endpointSecurity["OpenConnectionLifecycleServiceName"] as? String, "local.openconnection.policy.lifecycle")
        XCTAssertEqual(endpointSecurity["NSEndpointSecurityEarlyBoot"] as? Bool, false)
        XCTAssertEqual(endpointSecurity["NSEndpointSecurityRebootRequired"] as? Bool, false)
        XCTAssertNil(endpointSecurity["OpenConnectionPolicyServiceName"])
        XCTAssertEqual(endpointSecurity["OpenConnectionPolicyBundleIdentifier"] as? String, "local.openconnection.daemon")
        XCTAssertNotNil(endpointSecurity["NSSystemExtensionUsageDescription"] as? String)
        let app = try GoldenFile.plist("Config/AppInfo.plist")
        XCTAssertEqual(app["OpenConnectionSigningTeam"] as? String, "$(OPENCONNECTION_TEAM_ID)")
        XCTAssertNotNil(app["NSSystemExtensionUsageDescription"] as? String)
    }

    /// Pins invariants.md D58: every shipped plist carries the same build number and minimum macOS 15.4, so macOS compares one number.
    func testEveryPlistCarriesTheSameBuildNumberAndMinimumSystem() throws {
        let files = ["AppInfo", "FilterInfo", "EndpointSecurityInfo", "DaemonInfo", "CLIInfo"].map { "Config/\($0).plist" }
        let versions = try files.map { try XCTUnwrap(GoldenFile.plist($0)["CFBundleVersion"] as? String, $0) }
        XCTAssertEqual(Set(versions).count, 1, "\(versions)")
        for file in files {
            XCTAssertEqual(try GoldenFile.plist(file)["LSMinimumSystemVersion"] as? String, "15.4", file)
        }
    }

    /// Pins invariants.md D59 and K37 (BUG-DEP-02, BUG-UPD-04): the updater reads CFBundleVersion as one integer, and macOS replaces an
    /// installed system extension only when it increases. Every generated plist carries one integer, with no dot, that is above the first
    /// integer of the dotted build that was installed before (20261028.1855).
    func testBuildNumberIsOneIntegerTheUpdaterCanRead() throws {
        let versions = try ["AppInfo", "FilterInfo", "EndpointSecurityInfo", "DaemonInfo", "CLIInfo"].map {
            try XCTUnwrap(GoldenFile.plist("Config/\($0).plist")["CFBundleVersion"] as? String, $0)
        }
        for version in versions {
            let number = try XCTUnwrap(Int(version), "CFBundleVersion \(version) is not one integer")
            XCTAssertEqual(String(number), version, "no sign, no leading zero")
            XCTAssertGreaterThan(number, 20_261_028, "macOS compares 20261028.1855 component by component: the first integer must grow")
            XCTAssertLessThanOrEqual(number, Int(Int32.max))
        }
    }
}
