import Foundation
import PolicyWire
import Testing

@testable import OpenConnectionCLI

/// A tool run inside an app is booked as the app: the log names both, and is found by either.
@Suite struct LogViaTests {
    @Test("the tool is printed behind the app and found by --process")
    func theToolIsNamed() async {
        var row = TrafficConnectionRow(
            connectionID: "x", process: "/bin/bash", remoteAddress: "192.0.2.7", remotePort: 443, outcome: .allowed, firstSeen: 1_799_999_990,
            lastSeen: 1_799_999_990, bytesIn: 0, bytesOut: 0)
        row.via = "/usr/bin/curl"
        let service = FakeService(configuration: sampleConfiguration())
        service.rows = [row]
        for (filter, isFound) in [("curl", true), ("bash", true), ("wget", false)] {
            for command in [["log-traffic", "-b", "2020-01-01 00:00:00"], ["log"]] {
                let run = await invoke(command + ["--process", filter], service: service)
                #expect(run.out.contains("/bin/bash via /usr/bin/curl") == isFound, "\(command) \(filter): \(run.out)\(run.err)")
            }
        }
    }
}
