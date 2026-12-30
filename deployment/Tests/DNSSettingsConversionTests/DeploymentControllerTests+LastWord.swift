import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// What uninstall asks right before the service goes, which is when the service is told to take its data with it.
extension DeploymentControllerTests {
    @Test("the last word to the service comes when only the service is left, and a reason keeps the service", arguments: [nil, "It would not."])
    func theLastWordComesWhenOnlyTheServiceIsLeft(reason: String?) async throws {
        var asked = 0
        let run = UninstallRun(controller) { [log] in
            asked += 1
            #expect(!log.contains("daemon.unregister"))
            return reason
        }
        let requests = try await deactivations()
        service.finish(requests.filter)
        await settle()
        #expect(asked == 0, "one extension is still there")
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(asked == 1)
        #expect(log.contains("daemon.unregister") == (reason == nil))
        #expect((controller.uninstallStatus == "Not everything was removed. It would not.") == (reason != nil))
    }

    @Test("the service is not told anything while an extension stays")
    func theServiceIsNotToldWhileAnExtensionStays() async throws {
        var asked = 0
        let run = UninstallRun(controller) {
            asked += 1
            return nil
        }
        let requests = try await deactivations()
        service.fail(requests.filter, "refused")
        service.finish(requests.endpointSecurity)
        await settle()
        #expect(run.isFinished)
        #expect(asked == 0)
    }
}
