import Foundation
import PolicyCore
import PolicyWire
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
        #expect(graph.controls.everythingBlocked)
        await backend.setVerification(reported(filter: false, proxy: false))
        await store.mirror.handleChange(ChangeNotification(sequence: 1, kinds: [.filterVerification]))
        #expect(graph.controls.protection == .filterMissing)
        #expect(!graph.controls.everythingBlocked, "nothing is blocked while no filter asks")
        store.mirror.suspendRemote()
        #expect(graph.controls.protection == .noService)
        graph.controls.filterEnabled = false
        #expect(graph.controls.protection == .off)
    }
}
