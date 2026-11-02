import Foundation
import PolicyWire
import Testing

/// The Swift declaration and `deployment/identities.json` name the same services and bundles (CC-ARCH-03).
struct ServiceNamesTests {
    @Test("the service names match the identities file")
    func serviceNamesMatchTheIdentitiesFile() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("deployment/identities.json")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func value(_ path: String) -> String? {
            var node: Any? = json
            for key in path.split(separator: ".") { node = (node as? [String: Any])?[String(key)] }
            return node as? String
        }
        let expected: [(String, String)] = [
            ("namespace", ServiceNames.namespace), ("machServices.agent", ServiceNames.agentMachService),
            ("machServices.provider", ServiceNames.providerMachService), ("machServices.lifecycle", ServiceNames.lifecycleMachService),
            ("launchd.label", ServiceNames.launchdLabel), ("launchd.plist", ServiceNames.launchdPlistName),
            ("bundleIdentifiers.app", ServiceNames.appBundleIdentifier), ("bundleIdentifiers.filter", ServiceNames.filterBundleIdentifier),
            ("bundleIdentifiers.endpointSecurity", ServiceNames.endpointSecurityBundleIdentifier),
            ("bundleIdentifiers.daemon", ServiceNames.daemonBundleIdentifier), ("bundleIdentifiers.cli", ServiceNames.commandLineBundleIdentifier)
        ]
        for (path, swift) in expected { #expect(value(path) == swift, "\(path)") }
        #expect((json["labels"] as? [String] ?? []).contains(ServiceNames.logSubsystem), "the log subsystem is a listed label")
        #expect(ServiceLog.subsystem == ServiceNames.logSubsystem)
    }
}
