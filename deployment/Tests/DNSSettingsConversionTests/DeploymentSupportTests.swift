import Foundation
import PortsTestSupport
import ServiceManagement
import XCTest

@testable import DNSSettingsConversion

/// The deployment pieces that need no NetworkExtension or SystemExtensions objects (`Sources/DeploymentSupport.swift`): the wait uninstall
/// uses (BUG-DEP-04), the daemon step from the registration status (BUG-DEP-05) and the Endpoint Security availability text (BUG-DEP-03).
@MainActor
final class DeploymentSupportTests: XCTestCase {
    /// Pins BUG-DEP-04: nothing pending means no wait.
    func testNothingPendingReturnsAtOnce() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        let answered = await pending.waitUntilEmpty(limit: 30)
        XCTAssertTrue(answered)
        XCTAssertEqual(clock.sleeperCount, 0, "no timer is started when there is nothing to wait for")
    }

    /// Pins BUG-DEP-04: the wait ends when the last request ends (completed or failed alike), not before and not after a fixed time.
    func testWaitsUntilEveryRequestHasEnded() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.begin(1)
        pending.begin(2)
        var result: Bool?
        let waiter = Task { @MainActor in result = await pending.waitUntilEmpty(limit: 60) }
        await clock.waitForSleepers()
        XCTAssertNil(result)
        pending.end(1)
        XCTAssertNil(result, "one request is still pending")
        pending.end(2)
        await waiter.value
        XCTAssertEqual(result, true)
        XCTAssertTrue(pending.isEmpty)
    }

    /// Pins BUG-DEP-04: if the user never answers, the wait gives up with `false` (the daemon stays registered) and the request stays recorded.
    func testWaitGivesUpAfterTheLimitAndKeepsTheRequest() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.begin(7)
        let waiter = Task { @MainActor in await pending.waitUntilEmpty(limit: 300) }
        await clock.waitForSleepers()
        clock.advance(by: 299)
        XCTAssertEqual(clock.sleeperCount, 1, "the limit has not passed yet")
        clock.advance(by: 1)
        let answered = await waiter.value
        XCTAssertFalse(answered)
        XCTAssertFalse(pending.isEmpty)
        pending.end(7)
        XCTAssertTrue(pending.isEmpty)
    }

    /// Ending a request nobody began changes nothing, and two waiters are both released.
    func testUnknownKeyIsIgnoredAndEveryWaiterIsReleased() async {
        let clock = ManualClock()
        let pending = PendingRequests<Int>(clock: clock)
        pending.end(99)
        pending.begin(1)
        pending.end(99)
        XCTAssertFalse(pending.isEmpty)
        var results: [Bool] = []
        let first = Task { @MainActor in results.append(await pending.waitUntilEmpty(limit: 60)) }
        let second = Task { @MainActor in results.append(await pending.waitUntilEmpty(limit: 60)) }
        await clock.waitForSleepers(2)
        pending.end(1)
        await first.value
        await second.value
        XCTAssertEqual(results, [true, true])
    }

    /// Pins BUG-DEP-05: the step comes from what macOS reports. Approval pending is not completed; not registered gives no step.
    func testDaemonStepFollowsTheRegistrationStatus() {
        XCTAssertEqual(DeploymentStep.daemon(.enabled), .completed)
        XCTAssertEqual(DeploymentStep.daemon(.requiresApproval), .awaitingApproval)
        XCTAssertNil(DeploymentStep.daemon(.notRegistered))
        XCTAssertNil(DeploymentStep.daemon(.notFound))
    }

    /// Pins BUG-DEP-05 in the controller's source: `registerPolicyDaemon` reads the status after `register()` and no longer marks the step
    /// completed on its own. The status of the daemon is also looked at again while an approval is pending.
    func testRegisterPolicyDaemonSetsTheStepFromTheStatus() throws {
        let source = try GoldenFile.repository("deployment/Sources/DeploymentController.swift")
        let start = try XCTUnwrap(source.range(of: "func registerPolicyDaemon() throws {"))
        let end = try XCTUnwrap(source.range(of: "func activateFilter() throws {", range: start.upperBound..<source.endIndex))
        let body = String(source[start.lowerBound..<end.lowerBound])
        let register = try XCTUnwrap(body.range(of: "try service.register()"))
        let status = try XCTUnwrap(body.range(of: "DeploymentStep.daemon(service.status)"))
        XCTAssertLessThan(register.lowerBound, status.lowerBound)
        XCTAssertFalse(body.contains("daemonStep = .completed\n        status = \"Daemon registration requested"))
        let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let registerIndex = try XCTUnwrap(lines.firstIndex(of: "try service.register()"))
        XCTAssertNotEqual(lines[registerIndex + 1], "daemonStep = .completed", "the step is not set right after register()")
        XCTAssertTrue(source.contains("if daemonStep == .idle || daemonStep == .awaitingApproval,"))
    }

    private func appBundle(withEndpointSecurity: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oc-es-\(UUID().uuidString)")
        let app = root.appendingPathComponent("OpenConnection.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        if withEndpointSecurity {
            try FileManager.default.createDirectory(
                at: app.appendingPathComponent(EndpointSecurityAvailability.extensionPath), withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return app
    }

    /// Pins BUG-DEP-03: a build that carries the extension is told why it cannot run (not entitled), not that it has no extension; a build
    /// without the extension still says so. Both texts are true for their build.
    func testEndpointSecurityReasonSaysNotEntitledWhenTheBundleCarriesTheExtension() throws {
        let with = EndpointSecurityAvailability.reason(appBundle: try appBundle(withEndpointSecurity: true))
        XCTAssertTrue(with.contains("not entitled"), with)
        XCTAssertTrue(with.contains("com.apple.developer.endpoint-security.client"), with)
        XCTAssertFalse(with.contains("has no Endpoint Security extension"), with)
        let without = EndpointSecurityAvailability.reason(appBundle: try appBundle(withEndpointSecurity: false))
        XCTAssertEqual(without, "This build has no Endpoint Security extension.")
    }

    /// The extension path the check looks for is the one `verify.py` checks, and the activator uses the check.
    func testEndpointSecurityPathMatchesTheVerifierAndTheActivatorUsesIt() throws {
        let verifier = try GoldenFile.repository("deployment/verify.py")
        XCTAssertTrue(
            verifier.contains(
                "ENDPOINT_SECURITY_BUNDLE_PATH = 'Contents/Library/SystemExtensions/' + ENDPOINT_SECURITY_BUNDLE_IDENTIFIER + '.systemextension'"))
        let identifiers = try XCTUnwrap(GoldenFile.json("identities.json")["bundleIdentifiers"] as? [String: String])
        let identifier = try XCTUnwrap(identifiers["endpointSecurity"])
        XCTAssertEqual(EndpointSecurityAvailability.extensionPath, "Contents/Library/SystemExtensions/\(identifier).systemextension")
        let activator = try GoldenFile.repository("deployment/Sources/DeploymentActivator.swift")
        XCTAssertTrue(activator.contains("EndpointSecurityAvailability.reason(appBundle: Bundle.main.bundleURL)"))
        XCTAssertFalse(activator.contains(".unavailable(\"this build has no Endpoint Security extension.\")"))
    }
}
