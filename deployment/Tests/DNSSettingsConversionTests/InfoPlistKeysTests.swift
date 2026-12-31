import Foundation
import OpenConnectionKit
import Testing

/// Pins the Info.plist keys the extensions and the app read (invariants.md D61), the Network Extension provider classes and slots (D60),
/// and the build number (D59, K37, BUG-DEP-02).
struct InfoPlistKeysTests {
    private static let plistNames = ["AppInfo", "FilterInfo", "EndpointSecurityInfo", "DaemonInfo", "CLIInfo"].map { "Config/\($0).plist" }

    /// Pins invariants.md D60: the filter declares exactly the filter-data and DNS-proxy slots, each with its own class; the Mach service is
    /// under an App Group the filter declares; both classes carry the same `@objc` names in the platform sources.
    @Test("the filter declares the filter-data and DNS-proxy slots and a Mach service under its App Group")
    func providerSlotsClassesAndMachServiceGroup() throws {
        let filter = try DeploymentFiles.plist("Config/FilterInfo.plist")
        let network = try #require(filter["NetworkExtension"] as? [String: Any])
        let classes = try #require(network["NEProviderClasses"] as? [String: String])
        #expect(
            classes
                == [
                    "com.apple.networkextension.filter-data": "OpenConnectionXPCFilterDataProvider",
                    "com.apple.networkextension.dns-proxy": "OpenConnectionDNSProxyProvider"
                ])
        let machService = try #require(network["NEMachServiceName"] as? String)
        #expect(machService == "$(TeamIdentifierPrefix)local.openconnection.filter")
        let groups = try #require(DeploymentFiles.plist("Config/Filter.entitlements")["com.apple.security.application-groups"] as? [String])
        let withoutTeam = machService.replacingOccurrences(of: "$(TeamIdentifierPrefix)", with: "")
        #expect(groups.contains { withoutTeam.hasPrefix($0.replacingOccurrences(of: "$(TeamIdentifierPrefix)", with: "")) })
        #expect(try DeploymentFiles.repository("filter-platform/XPCDecisionBridge.swift").contains("@objc(OpenConnectionXPCFilterDataProvider)"))
        #expect(try DeploymentFiles.repository("filter-platform/DNSProxyProvider.swift").contains("@objc(OpenConnectionDNSProxyProvider)"))
    }

    /// Pins invariants.md D61: every Info.plist key that the filter, the Endpoint Security extension and the app read in their sources is
    /// present in the generated plist.
    @Test(
        "every Info.plist key a source reads is declared in the generated plist",
        arguments: [
            ("filter-platform/XPCDecisionBridge.swift", "Config/FilterInfo.plist"), ("filter-platform/DNSProxyProvider.swift", "Config/FilterInfo.plist"),
            ("endpoint-security/XPCLifecycleSender.swift", "Config/EndpointSecurityInfo.plist"),
            ("app/Sources/OpenConnectionKit/Models/ServiceConnection.swift", "Config/AppInfo.plist")
        ])
    func keysASourceReadsAreInTheGeneratedPlist(source: String, plistFile: String) throws {
        let keys = DeploymentFiles.captures(#"forInfoDictionaryKey: "([A-Za-z]+)""#, in: try DeploymentFiles.repository(source))
        #expect(!keys.isEmpty, "\(source)")
        let plist = try DeploymentFiles.plist(plistFile)
        for key in keys {
            #expect(plist[key] != nil, "\(source) reads \(key), which \(plistFile) does not declare")
        }
    }

    /// Pins invariants.md D61: the filter carries the policy service name, the daemon's bundle identifier and the team pin the Mach services
    /// and team pins need, and says why it installs.
    @Test("the filter plist carries the policy service, daemon identity and team pin")
    func filterPlistCarriesTheServicePins() throws {
        let filter = try DeploymentFiles.plist("Config/FilterInfo.plist")
        #expect(filter["OpenConnectionPolicyServiceName"] as? String == "local.openconnection.policy.provider")
        #expect(filter["OpenConnectionPolicyBundleIdentifier"] as? String == "local.openconnection.daemon")
        #expect(filter["OpenConnectionPolicyTeamIdentifier"] as? String == "$(OPENCONNECTION_TEAM_ID)")
        #expect(filter["NSSystemExtensionUsageDescription"] as? String != nil)
    }

    /// Pins invariants.md D61: the Endpoint Security extension names its lifecycle service and declares the two early-boot and reboot flags
    /// as false, and it has no provider-service key. The app reads its own signing team.
    @Test("the Endpoint Security plist names its lifecycle service and the app plist its signing team")
    func endpointSecurityAndAppKeys() throws {
        let endpointSecurity = try DeploymentFiles.plist("Config/EndpointSecurityInfo.plist")
        #expect(endpointSecurity["OpenConnectionLifecycleServiceName"] as? String == "local.openconnection.policy.lifecycle")
        #expect(endpointSecurity["NSEndpointSecurityEarlyBoot"] as? Bool == false)
        #expect(endpointSecurity["NSEndpointSecurityRebootRequired"] as? Bool == false)
        #expect(endpointSecurity["OpenConnectionPolicyServiceName"] == nil)
        #expect(endpointSecurity["OpenConnectionPolicyBundleIdentifier"] as? String == "local.openconnection.daemon")
        #expect(endpointSecurity["NSSystemExtensionUsageDescription"] as? String != nil)
        let app = try DeploymentFiles.plist("Config/AppInfo.plist")
        #expect(app["OpenConnectionSigningTeam"] as? String == "$(OPENCONNECTION_TEAM_ID)")
        #expect(app["NSSystemExtensionUsageDescription"] as? String != nil)
    }

    /// The app waits in the menu bar all day, so it runs with the allocator mode that keeps its memory small.
    @Test("the app is started with the space-saving allocator")
    func appStartsWithTheSpaceSavingAllocator() throws {
        #expect(try DeploymentFiles.plist("Config/AppInfo.plist")["LSEnvironment"] as? [String: String] == ["MallocSpaceEfficient": "1"])
    }

    /// Pins invariants.md D58: every shipped plist carries the same build number, so macOS compares one number.
    @Test("every shipped plist carries the same build number")
    func everyPlistCarriesTheSameBuildNumber() throws {
        let versions = try Self.plistNames.map { try #require(DeploymentFiles.plist($0)["CFBundleVersion"] as? String, "\($0)") }
        #expect(Set(versions).count == 1, "\(versions)")
    }

    /// Pins invariants.md D58: every shipped plist requires macOS 15.4.
    @Test("every shipped plist requires macOS 15.4", arguments: InfoPlistKeysTests.plistNames)
    func everyPlistRequiresMacOS154(file: String) throws {
        #expect(try DeploymentFiles.plist(file)["LSMinimumSystemVersion"] as? String == "15.4", "\(file)")
    }

    /// Pins invariants.md D59 and K37 (BUG-DEP-02, BUG-UPD-04): the updater reads CFBundleVersion as one integer, and macOS replaces an
    /// installed system extension only when it increases. Every generated plist carries one integer, with no dot, that is above the first
    /// integer of the dotted build that was installed before (20261028.1855).
    @Test("a plist's build number is one integer the updater can read and above the dotted build installed before", arguments: InfoPlistKeysTests.plistNames)
    func buildNumberIsOneIntegerTheUpdaterCanRead(file: String) throws {
        let version = try #require(DeploymentFiles.plist(file)["CFBundleVersion"] as? String, "\(file)")
        let number = try #require(Int(version), "CFBundleVersion \(version) is not one integer")
        #expect(String(number) == version, "no sign, no leading zero")
        #expect(number > 20_261_028, "macOS compares 20261028.1855 component by component: the first integer must grow")
        #expect(number <= Int(Int32.max))
    }

    @Test("the app's plist declares the link scheme the app answers")
    func appPlistDeclaresTheLinkScheme() throws {
        let types = try #require(DeploymentFiles.plist("Config/AppInfo.plist")["CFBundleURLTypes"] as? [[String: Any]])
        #expect(types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] } == [DeepLink.scheme])
    }

    @Test("the app's plist declares the type its windows drag to each other")
    func appPlistDeclaresTheDraggedType() throws {
        let types = try #require(DeploymentFiles.plist("Config/AppInfo.plist")["UTExportedTypeDeclarations"] as? [[String: Any]])
        let names = ["item", "item.site", "item.app", "item.rules", "row.rule", "row.entry", "row.blocked", "row.allowed", "row.app"]
            .map { "local.openconnection." + $0 }
        #expect(types.map { $0["UTTypeIdentifier"] as? String } == names)
        let source = try DeploymentFiles.repository("app/Sources/OpenConnectionKit/Models/Carried.swift")
        for name in names { #expect(source.contains("exportedAs: \"\(name)\"")) }
    }
}
