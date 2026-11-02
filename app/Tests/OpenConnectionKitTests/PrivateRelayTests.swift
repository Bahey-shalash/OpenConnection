import Foundation
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// Which hosts are the Private Relay's ingress.
@MainActor struct PrivateRelayTests {
    @Test("Private Relay ingress hosts are recognised")
    func privateRelayIngressHostsAreRecognised() {
        #expect(PrivateRelay.isIngress("mask.icloud.com"))
        #expect(PrivateRelay.isIngress("MASK-H2.icloud.com."))
        let connection = MonitorConnection(id: "1", processPath: "/x", host: "mask-api.icloud.com", remoteAddress: "192.0.2.1", firstSeen: Date())
        #expect(connection.throughPrivateRelay)
        #expect(!PrivateRelay.isIngress("notmask.icloud.com"))
        #expect(!PrivateRelay.isIngress("icloud.com"))
        let m = MonitorScreenModel()
        m.feed.clock = ManualClock(now: Date(timeIntervalSince1970: 1_000_000))
        #expect(m.privateRelayCount == 0)
    }
}
