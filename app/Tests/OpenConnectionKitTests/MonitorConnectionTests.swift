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
        #expect(place(nil, port: nil) == "192.0.2.7", "a site stopped at the lookup has no port to tell")
        #expect(place(.incoming, port: 22) == "192.0.2.7 on port 22")
        #expect(place(.incoming, port: nil) == "192.0.2.7")
    }

    @Test("an IPv6 address is set apart from its port")
    func aNumericIPv6AddressIsBracketed() {
        func shown(_ port: UInt16?) -> String {
            MonitorConnection(id: "a", processPath: "/bin/a", remoteAddress: "2001:db8::1", remotePort: port, firstSeen: Date(timeIntervalSince1970: 0)).place
        }
        #expect(shown(443) == "[2001:db8::1]:443")
        #expect(shown(nil) == "2001:db8::1")
    }

    @Test("a connection from the service keeps its direction and its protocol")
    func aRowOfTheServiceKeepsItsDirection() throws {
        var row = try FakeTraffic.row("a", process: "/usr/sbin/sshd", host: nil, domain: nil, lastSeen: 1_800_000_000, address: "192.0.2.7")
        #expect(MonitorConnection(traffic: row).direction == nil)
        #expect(MonitorConnection(traffic: row).transport == nil)
        row.direction = .incoming
        row.transport = .udp
        row.remotePort = 22
        let connection = MonitorConnection(traffic: row)
        #expect(connection.direction == .incoming)
        #expect(connection.transport == "udp")
        #expect(connection.place == "192.0.2.7 on port 22")
        row.direction = .outgoing
        #expect(MonitorConnection(traffic: row).direction == .outgoing)
    }

    @Test("a helper that is a part of macOS goes by its plain name")
    func helperOfMacOSGoesByItsPlainName() {
        func connection(via: String) -> MonitorConnection {
            MonitorConnection(id: "1", processPath: "/bin/a", remoteAddress: "192.0.2.1", firstSeen: Date(timeIntervalSince1970: 0), via: via)
        }
        #expect(connection(via: "/usr/sbin/mDNSResponder").viaName == tr("Name Lookup"))
        #expect(connection(via: "/usr/bin/ssh").viaName == "ssh")
    }
}
