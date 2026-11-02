import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// A rule made from a via row covers only that helper.
///
/// Placeholder: `TemporaryVerdictTests` is still an XCTest class, so this test cannot join it yet. Whoever converts it moves this test into
/// `TemporaryVerdictsTests` (the suite of the type `TemporaryVerdicts`) and deletes this file.
@MainActor struct TemporaryVerdictsViaRowTests {
    private let codium = "/Applications/VSCodium.app/Contents/MacOS/Electron"
    private let ssh = "/usr/bin/ssh"
    private func c(_ id: String, host: String, via: String? = nil) -> MonitorConnection {
        MonitorConnection(
            id: id, processPath: codium, host: host, remoteAddress: "192.0.2.1", firstSeen: Date(timeIntervalSince1970: 1_000_000),
            lastSeen: Date(timeIntervalSince1970: 1_000_000), sent: 10, via: via)
    }

    @Test("a rule from a via row covers only that helper")
    func ruleFromAViaRowCoversOnlyThatHelper() throws {
        let v = TemporaryVerdicts(store: makeStore())
        let r = try v.rule(
            action: .deny, connections: [c("2", host: "vcs.example.edu", via: ssh)], level: .domain, title: "example.edu", via: ssh, duration: .permanent)
        #expect(r.process?.path == codium)
        #expect(r.helper?.path == ssh)
        #expect(r.destination?.value == "example.edu")
        let plain = try v.rule(action: .deny, connections: [c("1", host: "open-vsx.org")], level: .process, title: "Electron", duration: .permanent)
        #expect(plain.helper == nil)
    }
}
