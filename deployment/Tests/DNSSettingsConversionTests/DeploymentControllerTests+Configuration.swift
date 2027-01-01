import DNSProxyCore
import Foundation
import PolicyWire
import Testing

@testable import DNSSettingsConversion

/// The filter and DNS proxy configurations the controller saves, what each failure reports, and the DNS proxy's later changes.
extension DeploymentControllerTests {
    /// A step of the configuration work after activation that can fail.
    enum ConfigurationFailure: Sendable, CustomTestStringConvertible {
        case filterLoad, filterSave, dnsProxyLoad, dnsProxySave

        var testDescription: String {
            switch self {
            case .filterLoad: "loading the filter configuration fails"
            case .filterSave: "saving the filter configuration fails"
            case .dnsProxyLoad: "loading the DNS proxy configuration fails"
            case .dnsProxySave: "saving the DNS proxy configuration fails"
            }
        }
    }

    @Test("the filter configuration saved after activation is the firewall's: sockets on, packets off, provided by our extension")
    func filterConfigurationSavedAfterActivationIsTheFirewalls() async throws {
        controller.dnsProxySettings = proxySettings()
        try await activateFilterAndAnswer()
        let expected = FilterConfiguration(
            description: "OpenConnection application firewall", organization: "OpenConnection", filterSockets: true, filterPackets: false,
            providerBundleIdentifier: ServiceNames.filterBundleIdentifier)
        #expect(filter.saved == [expected])
    }

    @Test("the DNS proxy configuration saved after activation names our one extension and carries the proxy settings")
    func dnsProxyConfigurationSavedAfterActivationCarriesTheSettings() async throws {
        let settings = proxySettings(activeProfile: "work")
        controller.dnsProxySettings = settings
        try await activateFilterAndAnswer()
        let saved = try #require(dnsProxy.saved.first)
        #expect(dnsProxy.saved.count == 1)
        #expect(saved.description == "OpenConnection DNS proxy")
        #expect(saved.providerBundleIdentifier == ServiceNames.filterBundleIdentifier, "one extension carries both providers")
        #expect(Array(saved.providerConfiguration.keys) == [DNSProxySettings.optionsKey])
        #expect(sameDictionary(saved.providerConfiguration, settings.providerConfiguration()))
    }

    @Test("a filter configuration that macOS refused can be saved again without a new extension request")
    func aRefusedFilterConfigurationCanBeSavedAgain() async throws {
        filter.saveFailure = FakeFailure(message: "permission denied")
        try await activateFilterAndAnswer()
        #expect(controller.filterConfigurationStep == .failed("permission denied"))
        filter.saveFailure = nil
        controller.configureFilter()
        await settle()
        #expect(controller.filterConfigurationStep == .completed)
        #expect(service.requests(.activation, filterID).count == 1)
    }

    @Test("without proxy settings the filter is configured and the DNS proxy is left alone, not failed")
    func activationWithoutProxySettingsLeavesTheDNSProxyStepIdle() async throws {
        try await activateFilterAndAnswer()
        #expect(controller.filterConfigurationStep == .completed)
        #expect(controller.dnsProxyConfigurationStep == .idle)
        #expect(controller.dnsProxyStatus == "DNS proxy not configured: no resolver settings were supplied.")
        #expect(!log.contains("dnsProxy.load"), "no proxy configuration is loaded or saved: \(log.entries)")
    }

    @Test(
        "a failing step of the configuration work is reported on its own step and does not stop the other configuration",
        arguments: [ConfigurationFailure.filterLoad, .filterSave, .dnsProxyLoad, .dnsProxySave])
    func failingConfigurationStepIsReportedAndTheOtherConfigurationGoesOn(failure: ConfigurationFailure) async throws {
        controller.dnsProxySettings = proxySettings()
        switch failure {
        case .filterLoad: filter.loadFailure = FakeFailure(message: "boom")
        case .filterSave: filter.saveFailure = FakeFailure(message: "boom")
        case .dnsProxyLoad: dnsProxy.loadFailure = FakeFailure(message: "boom")
        case .dnsProxySave: dnsProxy.saveFailure = FakeFailure(message: "boom")
        }
        try await activateFilterAndAnswer()
        switch failure {
        case .filterLoad:
            #expect(controller.filterConfigurationStep == .failed("boom"))
            #expect(controller.status == "Filter configuration could not load: boom")
            #expect(!log.contains("filter.save"), "a configuration that did not load is not saved")
        case .filterSave:
            #expect(controller.filterConfigurationStep == .failed("boom"))
            #expect(controller.status == "Filter configuration failed: boom")
        case .dnsProxyLoad:
            #expect(controller.dnsProxyConfigurationStep == .failed("boom"))
            #expect(controller.dnsProxyStatus == "DNS proxy configuration could not load: boom")
            #expect(!log.contains("dnsProxy.save"), "a configuration that did not load is not saved")
        case .dnsProxySave:
            #expect(controller.dnsProxyConfigurationStep == .failed("boom"))
            #expect(controller.dnsProxyStatus == "DNS proxy configuration failed: boom")
        }
        let otherStep = failure == .filterLoad || failure == .filterSave ? controller.dnsProxyConfigurationStep : controller.filterConfigurationStep
        #expect(otherStep == .completed, "the other configuration was still saved")
        #expect(controller.extensionStep == .completed, "the extension itself stays active")
    }

    @Test("configuring the DNS proxy tells the host and shows the step as requested before the system has answered")
    func configuringTheDNSProxyTellsTheHostFirst() async {
        let settings = proxySettings(activeProfile: "home")
        var told: [DNSProxySettings?] = []
        controller.onProxySettings = { told.append($0) }
        controller.configureDNSProxy(settings)
        #expect(told == [settings])
        #expect(controller.dnsProxySettings == settings)
        #expect(controller.dnsProxyConfigurationStep == .requested)
        #expect(log.entries.isEmpty, "the system is called after this call has returned")
        await settle()
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(log.entries == ["dnsProxy.load", "dnsProxy.save"])
    }

    @Test("disabling the filter saves it switched off")
    func disablingTheFilterSavesItSwitchedOff() async {
        #expect(await controller.disableFilter() == nil)
        #expect(log.entries == ["filter.load", "filter.saveDisabled"])
        #expect(controller.filterConfigurationStep == .idle)
    }

    @Test("a filter that macOS does not switch off is still on, and the reason is given", arguments: [true, false])
    func filterThatStaysOnIsStillOn(loads: Bool) async throws {
        try await activateFilterAndAnswer()
        if loads { filter.saveFailure = FakeFailure(message: "denied") } else { filter.loadFailure = FakeFailure(message: "denied") }
        #expect(await controller.disableFilter() == "denied")
        #expect(controller.filterConfigurationStep == .completed)
        (filter.saveFailure, filter.loadFailure) = (nil, nil)
        #expect(await controller.disableFilter() == nil)
        await controller.refreshInstalledState()
        #expect(controller.filterConfigurationStep == .idle)
    }

    @Test("disabling the DNS proxy tells the host, then loads the configuration and saves it switched off")
    func disablingTheDNSProxyTellsTheHostThenSavesItSwitchedOff() async {
        var told: [DNSProxySettings?] = [proxySettings()]
        controller.onProxySettings = { told.append($0) }
        controller.disableDNSProxy()
        #expect(told == [proxySettings(), nil])
        await settle()
        #expect(log.entries == ["dnsProxy.load", "dnsProxy.saveDisabled"])
        #expect(controller.dnsProxyConfigurationStep == .idle)
        #expect(controller.dnsProxyStatus == "DNS proxy disabled.")
        #expect(dnsProxy.saved.isEmpty, "the configuration itself is left as it was")
    }

    @Test("a DNS proxy that cannot be loaded is not disabled and the step stays as it was")
    func dnsProxyThatCannotBeLoadedIsNotDisabled() async throws {
        controller.dnsProxySettings = proxySettings()
        try await activateFilterAndAnswer()
        dnsProxy.loadFailure = FakeFailure(message: "no access")
        controller.disableDNSProxy()
        await settle()
        #expect(controller.dnsProxyStatus == "DNS proxy configuration could not load: no access")
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(dnsProxy.disabledSaves == 0)
    }

    @Test("a DNS proxy that cannot be saved switched off reports it")
    func dnsProxyThatCannotBeSavedSwitchedOffReportsIt() async {
        dnsProxy.saveFailure = FakeFailure(message: "denied")
        controller.disableDNSProxy()
        await settle()
        #expect(controller.dnsProxyConfigurationStep == .failed("denied"))
        #expect(controller.dnsProxyStatus == "DNS proxy could not be disabled: denied")
    }

    @Test("a profile change is kept for the next configuration and saves nothing: the running proxy asks the service itself")
    func profileChangeIsKeptForTheNextConfiguration() async {
        controller.configureDNSProxy(proxySettings(activeProfile: nil))
        await settle()
        let before = dnsProxy.saved.count
        controller.applyDNSActiveProfile("work")
        await settle()
        #expect(controller.dnsProxySettings?.activeProfile == "work")
        #expect(controller.dnsProxyConfigurationStep == .completed)
        #expect(dnsProxy.saved.count == before)
    }

    @Test("a profile change without proxy settings does nothing, so it cannot configure a proxy by itself")
    func profileChangeWithoutProxySettingsDoesNothing() async {
        controller.applyDNSActiveProfile("work")
        await settle()
        #expect(controller.dnsProxySettings == nil)
        #expect(log.entries.isEmpty)
    }
}
