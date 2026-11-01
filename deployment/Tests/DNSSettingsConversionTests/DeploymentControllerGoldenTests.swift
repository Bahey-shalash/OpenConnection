import Foundation
import Testing

/// Pins what `Sources/DeploymentController.swift` says, as text (invariants.md D63, K26). The controller holds `NEFilterManager.shared()`,
/// `NEDNSProxyManager.shared()` and `OSSystemExtensionManager.shared` directly and is not compiled by this package, so these are
/// source-level pins of the Network Extension preferences it writes (D63), the uninstall order (K26, BUG-DEP-04) and the daemon step
/// (BUG-DEP-05), not behaviour. A fake activator would need a seam in the controller; `PendingRequestsTests` tests the waiting itself,
/// which the controller uses.
struct DeploymentControllerGoldenTests {
    private func controller() throws -> String {
        try DeploymentFiles.repository("deployment/Sources/DeploymentController.swift")
    }

    /// The body of `uninstallAll()` in the controller's source.
    private func uninstallBody() throws -> String {
        let source = try controller()
        let start = try #require(source.range(of: "func uninstallAll() async {"))
        let end = try #require(
            source.range(of: "private func removeConfiguration(_ manager: NEFilterManager)", range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
    }

    /// Pins invariants.md D63: the filter manager's description, organization, socket filtering on, packet filtering off, firewall grade, and
    /// the data provider bundle identifier.
    @Test(
        "the controller writes the filter manager's description, organization, filtering, grade and provider",
        arguments: [
            #"self.filterManager.localizedDescription = "OpenConnection application firewall""#,
            #"configuration.organization = "OpenConnection""#, "configuration.filterSockets = true", "configuration.filterPackets = false",
            "self.filterManager.grade = .firewall", "configuration.filterDataProviderBundleIdentifier = self.extensionIdentifier",
            "private let extensionIdentifier = ServiceNames.filterBundleIdentifier"
        ])
    func controllerWritesTheFilterManagerPreference(line: String) throws {
        #expect(try controller().contains(line), "\(line)")
    }

    /// Pins invariants.md D63: the DNS proxy manager's description and its provider bundle identifier, from the controller's source.
    @Test(
        "the controller writes the DNS proxy manager's description, provider and configuration",
        arguments: [
            #"self.dnsProxyManager.localizedDescription = "OpenConnection DNS proxy""#,
            "proxyProtocol.providerBundleIdentifier = self.extensionIdentifier",
            "proxyProtocol.providerConfiguration = settings.providerConfiguration()"
        ])
    func controllerWritesTheDNSProxyManagerPreference(line: String) throws {
        #expect(try controller().contains(line), "\(line)")
    }

    /// Pins invariants.md D63: the settings key the proxy's configuration is stored under.
    @Test("the DNS proxy settings are stored under the key the controller writes")
    func dnsProxyConfigurationKey() throws {
        let settings = try DeploymentFiles.repository("platform/DNSProxyCore/DNSProxySettings.swift")
        #expect(settings.contains(#"static let optionsKey = "OpenConnectionDNSProxySettings""#))
        #expect(settings.contains("func providerConfiguration() -> [String: Any] { [Self.optionsKey: dictionary()] }"))
    }

    /// Pins invariants.md K26: uninstall submits the deactivation requests for both extensions before it unregisters the daemon.
    @Test("uninstall submits the deactivation requests before it unregisters the daemon")
    func deactivationIsSubmittedBeforeTheDaemonIsUnregistered() throws {
        let body = try uninstallBody()
        let submit = try #require(body.range(of: "OSSystemExtensionManager.shared.submitRequest(request)"))
        let unregister = try #require(body.range(of: "SMAppService.daemon(plistName: ServiceNames.launchdPlistName).unregister()"))
        #expect(submit.lowerBound < unregister.lowerBound)
        #expect(body.contains("deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main)"))
    }

    /// Pins invariants.md K26 (BUG-DEP-04): the daemon is unregistered when the deactivations finish, not after a fixed wait.
    @Test("uninstall waits no fixed interval before unregistering the daemon")
    func noFixedWaitBeforeUnregisteringTheDaemon() throws {
        let body = try uninstallBody()
        #expect(!body.contains("Task.sleep"), "uninstallAll waits a fixed interval before unregistering the daemon")
    }

    /// Pins invariants.md K26 (BUG-DEP-04): uninstall waits for every submitted deactivation to end, and only then unregisters the daemon; a
    /// wait that ran out leaves the daemon registered. Every delegate path that ends a deactivation request reports it.
    @Test("the daemon is unregistered only after every deactivation has ended")
    func daemonIsUnregisteredOnlyAfterEveryDeactivationHasEnded() throws {
        let body = try uninstallBody()
        let begin = try #require(body.range(of: "pendingDeactivations.begin(ObjectIdentifier(request))"))
        let submit = try #require(body.range(of: "OSSystemExtensionManager.shared.submitRequest(request)"))
        let wait = try #require(body.range(of: "await pendingDeactivations.waitUntilEmpty("))
        let unregister = try #require(body.range(of: "SMAppService.daemon(plistName: ServiceNames.launchdPlistName).unregister()"))
        #expect(begin.lowerBound < submit.lowerBound, "recorded before it can answer")
        #expect(submit.lowerBound < wait.lowerBound)
        #expect(wait.lowerBound < unregister.lowerBound)
        #expect(body.contains("if extensionsAnswered {"), "no answer in time: the daemon stays")
        let source = try controller()
        #expect(source.components(separatedBy: "pendingDeactivations.end(ObjectIdentifier(request))").count - 1 == 2, "didFail and didFinish")
    }

    /// Pins BUG-DEP-05 in the controller's source: `registerPolicyDaemon` reads the status after `register()` and no longer marks the step
    /// completed on its own. The status of the daemon is also looked at again while an approval is pending.
    @Test("registering the daemon sets the step from the registration status")
    func registerPolicyDaemonSetsTheStepFromTheStatus() throws {
        let source = try controller()
        let start = try #require(source.range(of: "func registerPolicyDaemon() throws {"))
        let end = try #require(source.range(of: "func activateFilter() throws {", range: start.upperBound..<source.endIndex))
        let body = String(source[start.lowerBound..<end.lowerBound])
        let register = try #require(body.range(of: "try service.register()"))
        let status = try #require(body.range(of: "DeploymentStep.daemon(service.status)"))
        #expect(register.lowerBound < status.lowerBound)
        #expect(!body.contains("daemonStep = .completed\n        status = \"Daemon registration requested"))
        let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let registerIndex = try #require(lines.firstIndex(of: "try service.register()"))
        #expect(lines[registerIndex + 1] != "daemonStep = .completed", "the step is not set right after register()")
        #expect(source.contains("if daemonStep == .idle || daemonStep == .awaitingApproval,"))
    }
}
