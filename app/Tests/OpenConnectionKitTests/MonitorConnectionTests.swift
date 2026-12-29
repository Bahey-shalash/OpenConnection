import Foundation
import Testing

@testable import OpenConnectionKit

struct MonitorConnectionTests {
    private func place(_ direction: MonitorConnection.Direction?, port: UInt16?) -> String {
        MonitorConnection(
            id: "a", processPath: "/usr/sbin/sshd", remoteAddress: "192.0.2.7", remotePort: port, direction: direction,
            firstSeen: Date(timeIntervalSince1970: 1_800_000_000)
        ).place
    }

    @Test("the port stands behind a server's address, and by itself for a connection that came in")
    func thePortStandsWhereItBelongs() {
        #expect(place(.outgoing, port: 443) == "192.0.2.7:443")
        #expect(place(nil, port: nil) == "192.0.2.7:?")
        #expect(place(.incoming, port: 22) == "192.0.2.7 on port 22")
        #expect(place(.incoming, port: nil) == "192.0.2.7")
    }
}
