import Foundation

@testable import DNSProxyCore

/// Captures every event the handler produces.
final class EventLog: DNSTelemetryRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DNSQueryEvent] = []
    private(set) var began = 0
    func queryBegan() { lock.withLock { began += 1 } }
    func queryEnded(_ event: DNSQueryEvent) { lock.withLock { items.append(event) } }
    var events: [DNSQueryEvent] { lock.withLock { items } }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var state = false
    var value: Bool {
        get { lock.withLock { state } }
        set { lock.withLock { state = newValue } }
    }
}
