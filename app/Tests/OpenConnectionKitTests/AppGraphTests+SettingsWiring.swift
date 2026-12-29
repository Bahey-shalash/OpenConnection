import Foundation
import Testing

@testable import OpenConnectionKit

/// The settings drive the models, and the placeholders answer where no real collaborator is wired.
extension AppGraphTests {
    @Test("the settings drive the models")
    func settingsDriveTheModels() {
        let model = AppGraph.testing()
        model.controls.operationMode = .silentAllow
        #expect(model.store.mode == .silentAllow)
        model.controls.filterEnabled = false
        #expect(!model.store.settings.general.filterEnabled)
        #expect(model.alerts.context.settings().timeoutSeconds == 30)
        model.store.settings.alert.timeoutSeconds = 45
        #expect(model.alerts.context.settings().timeoutSeconds == 45)
        model.store.settings.monitor.range = .day
        #expect(model.monitor.range == .day)
        model.monitor.hierarchy = .domain
        #expect(model.store.settings.monitor.hierarchy == .domain)
        model.store.settings.security.allowRuleEditing = false
        #expect(model.store.editingLocked)
    }

    @Test("the DNS test runs once a service is connected, and the update check uses the updater the graph was given")
    func dnsTestAndTheUpdateCheckUseTheCollaboratorsTheGraphWasGiven() async throws {
        let model = AppGraph.testing()
        #expect(!model.dnsTest.canRun)
        await model.dnsTest.run()
        #expect(model.dnsTest.result == nil)
        model.dns.source = try FakeDNS()
        #expect(model.dnsTest.canRun)
        await model.updates.check(force: true)
        #expect(model.updates.statusText?.contains("No update feed is configured") == true)
        #expect(!model.updates.isConfigured)
    }
}
