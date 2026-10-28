import Foundation
import XCTest

/// Pins the uninstall order (invariants.md K26, BUG-DEP-04). The rule is that the daemon is unregistered only after the extension
/// deactivation requests have completed or failed. A fake activator would need a seam in `DeploymentController`, which holds
/// `NEFilterManager.shared()`, `NEDNSProxyManager.shared()` and `OSSystemExtensionManager.shared` directly and is not compiled by this
/// package. So the pins here are source-level: the order of the calls, and (as an expected failure) the removal of the fixed sleep.
final class UninstallOrderTests: XCTestCase {
    /// The body of `uninstallAll()` in the controller's source.
    private func uninstallBody() throws -> String {
        let source = try GoldenFile.repository("deployment/Sources/DeploymentController.swift")
        let start = try XCTUnwrap(source.range(of: "func uninstallAll() async {"))
        let end = try XCTUnwrap(source.range(of: "private func removeConfiguration(_ manager: NEFilterManager)", range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
    }

    /// Pins invariants.md K26: uninstall submits the deactivation requests for both extensions before it unregisters the daemon.
    func testDeactivationIsSubmittedBeforeTheDaemonIsUnregistered() throws {
        let body = try uninstallBody()
        let submit = try XCTUnwrap(body.range(of: "OSSystemExtensionManager.shared.submitRequest(request)"))
        let unregister = try XCTUnwrap(body.range(of: "SMAppService.daemon(plistName: \"local.openconnection.policy.plist\").unregister()"))
        XCTAssertLessThan(submit.lowerBound, unregister.lowerBound)
        XCTAssertTrue(body.contains("deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main)"))
    }

    /// Pins invariants.md K26 (BUG-DEP-04): the daemon is unregistered when the deactivations finish, not after a fixed wait. This fails
    /// while `uninstallAll` sleeps for a fixed interval, which is the expected failure.
    func testNoFixedWaitBeforeUnregisteringTheDaemon() throws {
        let body = try uninstallBody()
        XCTExpectFailure("BUG-DEP-04: uninstallAll unregisters the daemon after a fixed 3 s, whether or not the extensions have stopped") {
            XCTAssertFalse(body.contains("Task.sleep"), "uninstallAll waits a fixed interval before unregistering the daemon")
        }
    }
}
