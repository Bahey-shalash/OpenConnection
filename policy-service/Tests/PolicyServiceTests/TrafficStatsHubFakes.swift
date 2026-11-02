import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import Testing
import TrafficStats

@testable import PolicyService

final class EventRecorder: DecisionObserver, @unchecked Sendable {
    let lock = NSLock()
    var stored: [DecisionEvent] = []
    func decisionMade(_ event: DecisionEvent) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }
    var events: [DecisionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
