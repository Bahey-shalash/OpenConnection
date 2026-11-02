@testable import TrafficStats

// Event builders shared by the suites of `TrafficHistory` and `PersistentTrafficHistory`. A builder that one file alone uses stays in
// that file.

/// An open event of the default user with the usual address and port.
func openEv(
    _ t: Int64, _ id: String, proc: String = "team.app", host: String? = "cdn.example.com", rule: String? = "r1", outcome: Outcome = .allowed,
    addr: String = "203.0.113.5"
) -> TrafficEvent {
    .open(at: t, connectionID: id, codeIdentity: proc, host: host, remoteAddress: addr, remotePort: 443, ruleID: rule, outcome: outcome)
}

func dataEv(_ t: Int64, _ id: String, _ i: UInt64, _ o: UInt64) -> TrafficEvent { .data(at: t, connectionID: id, bytesIn: i, bytesOut: o) }

/// An open event of `user`.
func userOpen(
    _ at: Int64, _ id: String, user: UInt32, proc: String = "app.A", host: String? = "cdn.example.com", rule: String? = "r1"
) -> TrafficEvent {
    .open(
        at: at, connectionID: id, codeIdentity: proc, host: host, remoteAddress: "203.0.113.5", remotePort: 443, ruleID: rule, outcome: .allowed, userID: user)
}

/// A data event of `user`.
func userData(_ at: Int64, _ id: String, user: UInt32, _ i: UInt64, _ o: UInt64 = 0) -> TrafficEvent {
    .data(at: at, connectionID: id, bytesIn: i, bytesOut: o, userID: user)
}

/// The helper program and the app that started it, for the `via` field of an open event.
let viaHelper = "/usr/bin/ssh"
let viaApp = "/Applications/VSCodium.app/Contents/MacOS/Electron"

/// An open event of `proc` that went through `via`.
func viaOpen(_ at: Int64, _ id: String, user: UInt32 = 0, proc: String = viaApp, via: String? = viaHelper) -> TrafficEvent {
    .open(
        at: at, connectionID: id, codeIdentity: proc, host: "host.example.com", remoteAddress: "203.0.113.5", remotePort: 22, ruleID: "r1",
        outcome: .allowed, userID: user, via: via)
}

/// The program of the owner report about repeated connections, and its connection number `i` to a new address.
let repeatProcess = "/Library/Parallels Guest Tools/prltoolsd"

func repeatOpen(_ i: Int, address: String, at: Int64, rule: String? = nil) -> TrafficEvent {
    .open(
        at: at, connectionID: "flow-\(i)", codeIdentity: repeatProcess, host: address, remoteAddress: address, remotePort: 443, ruleID: rule,
        outcome: .allowed, userID: 501)
}

extension KeyTable {
    /// Slots in use, the fixed one included.
    var used: Int { names.count - free.count }
}
