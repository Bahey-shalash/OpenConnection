import Foundation
import PolicyCore
import PolicyWire
import Testing

@testable import DaemonHost

struct NetworkSnapshotTests {
    @Test("a path observation converts to the context the profile logic uses")
    func pathObservationConvertsToTheContextTheProfileLogicUses() {
        let snapshot = NetworkSnapshot(satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "10.0.0.1", ssid: "Net", observedAt: Date())
        let context = snapshot.context
        #expect(context.networkFingerprint == "gw:10.0.0.1")
        #expect(context.wifiSSID == "Net")
        #expect(context.interfaceName == "en0")
    }
}
