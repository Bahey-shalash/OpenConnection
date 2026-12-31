import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import Testing

@testable import OpenConnectionKit

/// "Protected" is a claim about the filter, so it needs the service's word that the filter is connected, not a switch that is on.
@MainActor struct ProtectionStateTests {
    private func reported(filter: Bool?, proxy: Bool?) -> FilterVerificationStatus {
        FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: filter, dnsProxyConnected: proxy)
    }

    @Test("only a connected filter counts as protection")
    func onlyAConnectedFilterCounts() {
        func state(on: Bool = true, connected: Bool = true, _ status: FilterVerificationStatus?, needsDNSProxy: Bool = true) -> ProtectionState {
            ProtectionState(filterEnabled: on, connected: connected, status: status, needsDNSProxy: needsDNSProxy)
        }
        let all = reported(filter: true, proxy: true)
        #expect(state(all) == .protected)
        #expect(state(on: false, all) == .off)
        #expect(state(connected: false, all) == .noService, "an old status is no proof")
        #expect(state(nil) == .filterMissing)
        #expect(state(reported(filter: nil, proxy: nil)) == .filterMissing, "a service that does not say so proves nothing")
        #expect(state(reported(filter: false, proxy: true)) == .filterMissing)
        #expect(state(reported(filter: true, proxy: false)) == .namesUnchecked)
        #expect(state(reported(filter: true, proxy: false), needsDNSProxy: false) == .protected)
        #expect(ProtectionState.allCases.filter(\.isBroken) == [.noService, .filterMissing])
        #expect(ProtectionState.allCases.filter(\.isFiltering) == [.namesUnchecked, .protected], "off and broken let everything through")
    }

    @Test("the controls follow the service: attached, filter gone, service away")
    func theControlsFollowTheService() async throws {
        let backend = FakeBackend()
        await backend.setVerification(reported(filter: true, proxy: false))
        let graph = AppGraph.testing()
        let store = graph.store
        #expect(graph.controls.protection == .noService)
        await store.attach(backend)
        #expect(graph.controls.protection == .protected, "no list needs names yet")
        graph.controls.blockAllTraffic = true
        #expect(graph.controls.everythingBlocked && graph.controls.canSwitch)
        store.settings.general.filterEnabled = false  // by the command line tool, say
        #expect(graph.controls.everythingBlocked, "the service looks at this first")
        #expect(graph.home.headline == "Every new connection is blocked")
        store.settings.general.filterEnabled = true
        await backend.setVerification(reported(filter: false, proxy: false))
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.filterVerification]))
        #expect(graph.controls.protection == .filterMissing)
        #expect(!graph.controls.everythingBlocked, "nothing is blocked while no filter asks")
        store.mirror.suspendRemote()
        #expect(graph.controls.protection == .noService)
        #expect(!graph.controls.canSwitch, "nobody would carry it out")
        graph.controls.filterEnabled = false
        #expect(graph.controls.protection == .off)
    }

    @Test("a missing part is no fault while the app or the service starts, and one that was there and went is")
    func aMissingPartIsNoFaultWhileStarting() async throws {
        let clock = ManualClock()
        let graph = AppGraph.testing(clock: clock)
        let controls = graph.controls
        controls.beginStart()
        #expect(controls.protection == .starting && !controls.protection.isBroken && !controls.protection.isFiltering)
        #expect(graph.home.headline == tr("Starting up…"))
        await clock.waitForSleepers()
        clock.advance(by: QuickControls.startTime - 1)
        #expect(controls.protection == .starting)
        clock.advance(by: 1)
        await until("the start is over") { controls.protection == .noService }
        controls.beginStart()
        controls.serviceLeft()
        #expect(controls.protection == .noService, "the service was there and went away")
        controls.beginStart()
        controls.filterEnabled = false
        #expect(controls.protection == .off, "switched off is not starting")
    }

    @Test("a service that is back within three seconds is no alarm, and one that stays away is")
    func aServiceThatIsBackAtOnceIsNoAlarm() async throws {
        let clock = ManualClock()
        let backend = FakeBackend()
        await backend.setVerification(reported(filter: true, proxy: true))
        let graph = AppGraph.testing(clock: clock)
        let controls = graph.controls
        await graph.store.attach(backend)
        graph.store.settings.dns.enabled = true
        func leave() {
            controls.serviceLeft()
            graph.store.suspendRemote()
        }
        leave()
        #expect(controls.protection == .protected && !controls.canSwitch)
        #expect(graph.store.syncMessage == nil)
        await clock.waitForSleepers(2)
        clock.advance(by: QuickControls.returnTime - 1)
        await backend.setVerification(reported(filter: false, proxy: false))
        await graph.store.attach(backend)
        #expect(controls.protection == .protected, "the filter finds the new service in a moment")
        await backend.setVerification(reported(filter: true, proxy: false))
        await graph.store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.filterVerification]))
        #expect(controls.protection == .protected, "and so does the DNS proxy, a little later")
        await backend.setVerification(reported(filter: true, proxy: true))
        await graph.store.mirror.handleChange(ChangeNotification(sequence: 2, kinds: [.filterVerification]))
        clock.advance(by: 1)
        await until("the wait is over") { !controls.isReturning }
        #expect(controls.protection == .protected)

        leave()
        controls.serviceLeft()
        await clock.waitForSleepers(2)
        clock.advance(by: QuickControls.returnTime)
        await until("the alarm") { controls.protection == .noService }
        controls.serviceLeft()
        #expect(controls.protection == .noService, "another try that fails is no new loss")
        await until("the message") { graph.store.syncMessage == RuleRepository.serviceAwayMessage }
    }

    @Test("nothing is shown as chosen until the service has said what is set")
    func nothingIsChosenUntilTheServiceSaysSo() async {
        let graph = AppGraph.testing()
        let controls = graph.controls
        controls.beginStart()
        #expect(controls.knownMode == .interactive && controls.canSwitch, "a copy without a service has only its own file")
        controls.expectsService = { true }
        #expect(controls.knownMode == nil && !controls.canSwitch)
        let backend = FakeBackend()
        await graph.store.attach(backend)
        #expect(controls.knownMode == controls.operationMode && controls.canSwitch)
    }
}
