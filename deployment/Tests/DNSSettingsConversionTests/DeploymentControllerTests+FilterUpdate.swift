import Testing

@testable import DNSSettingsConversion

/// The replacement of an installed filter after the app was updated.
extension DeploymentControllerTests {
    private func launch(installed: ExtensionState?, bundled: String?) async {
        service.installed[filterID] = installed.map { [$0] }
        service.bundled[filterID] = bundled
        await controller.refreshInstalledState()
        await controller.replaceOutdatedFilter()
    }
    private func enabled(_ version: String) -> ExtensionState {
        ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false, version: version)
    }

    /// Found in the test VM: after three updates of the app macOS still ran the filter of the first one.
    @Test("an older installed filter is replaced once, and its configurations are left alone")
    func anOlderInstalledFilterIsReplacedOnce() async throws {
        await launch(installed: enabled("999"), bundled: "1000")
        let request = try #require(service.requests(.activation, filterID).first)
        #expect(service.offerReplacement(request, existing: filterID, replacement: filterID) == .replace)
        #expect(controller.extensionStep == .completed, "the installed filter works until the new one takes over")
        service.finish(request)
        await settle()
        #expect(controller.status == "Filter updated.")
        #expect(!log.contains("filter.save") && !log.contains("dnsProxy.save"))
        await controller.replaceOutdatedFilter()
        #expect(service.requests(.activation, filterID).count == 1)
    }

    @Test(
        "nothing is asked for when the installed filter is current or newer, not approved, being removed or unknown",
        arguments: [
            (ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false, version: "1000"), "1000"),
            (ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false, version: "1001"), "1000"),
            (ExtensionState(isEnabled: false, isUninstalling: false, isAwaitingUserApproval: true, version: "1"), "1000"),
            (ExtensionState(isEnabled: true, isUninstalling: true, isAwaitingUserApproval: false, version: "1"), "1000"),
            (ExtensionState(isEnabled: true, isUninstalling: false, isAwaitingUserApproval: false, version: "1"), nil), (nil, "1000")
        ] as [(ExtensionState?, String?)])
    func nothingIsAskedForOtherwise(installed: ExtensionState?, bundled: String?) async {
        await launch(installed: installed, bundled: bundled)
        #expect(service.submitted.isEmpty)
    }

    @Test("a failed update says so, keeps the installed filter shown as working and is not repeated until the next launch")
    func aFailedUpdateKeepsTheInstalledFilter() async throws {
        await launch(installed: enabled("1"), bundled: "2")
        service.fail(try #require(service.submitted.first), "no space left")
        #expect(controller.extensionStep == .completed)
        #expect(controller.status == "The filter could not be updated and the installed version stays: no space left")
        await controller.replaceOutdatedFilter()
        #expect(service.submitted.count == 1)
    }
}
