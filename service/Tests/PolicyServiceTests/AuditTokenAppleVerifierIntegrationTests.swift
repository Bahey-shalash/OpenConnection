import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// The Apple check against running Apple code (a child of `/bin/sleep`) and through the provider.
@Suite(.tags(.integration))
struct AuditTokenAppleVerifierIntegrationTests {
    @Test("the real verifier answers from the running code")
    func realVerifierAnswersFromTheRunningCode() throws {
        let verifier = AuditTokenAppleVerifier(checker: CodeSignatureChecker(), clock: SystemClock())
        #expect(!(verifier.isAppleProgram(instanceID: "instance-A")))
        #expect(!(verifier.isAppleProgram(instanceID: "audit-token:not-base64!")))
        #expect(!(verifier.isAppleProgram(instanceID: syntheticInstanceID(pid: Int32.max))))
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        guard let token = ResponsibleProcess.Environment.live.auditToken(sleeper.processIdentifier) else { try Test.cancel("no audit token for the child") }
        #expect(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(token)))
        #expect(verifier.isAppleProgram(instanceID: InstanceToken.instanceID(token)), "the remembered answer is the same")
    }

    @Test("an Apple program through the provider is judged by the real signature check")
    func appleProgramThroughTheProviderUsesTheRealSignatureCheck() async throws {
        let h = try await ServiceHarness.make()
        defer { Task { await h.shutdown() } }
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer {
            sleeper.terminate()
            sleeper.waitUntilExit()
        }
        guard let appleToken = ResponsibleProcess.Environment.live.auditToken(sleeper.processIdentifier) else {
            try Test.cancel("no audit token for the child")
        }
        let provider = h.connectProvider()
        let apple = try await h.admit(provider, address: "198.51.100.20", token: appleToken)
        #expect(apple.evaluation.state == .decided)
        #expect(apple.evaluation.decision?.action == .allow)
        #expect(apple.evaluation.decision?.reason == "Apple program allowed by setting")
        // The test process itself (linker-signed) is not Apple's: it asks.
        let mine = try await h.admit(provider, address: "198.51.100.21")
        #expect(mine.evaluation.state == .pending)
        // Switch the setting off through the saved settings: the next Apple flow asks.
        let current = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(
            SettingsChange(expectedRevision: current.revision, data: Data(#"{"settings":{"general":{"allowApplePrograms":false}}}"#.utf8)))
        let off = try await h.admit(provider, address: "198.51.100.22", token: appleToken)
        #expect(off.evaluation.state == .pending)
    }
}
