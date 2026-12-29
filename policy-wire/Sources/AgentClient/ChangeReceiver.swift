import Foundation
import PolicyWire

/// Exported on the client's connection so the service can push change hints. Only forwards what it is given.
final class ChangeReceiver: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private let log: ServiceLog
    init(log: ServiceLog = .shared) { self.log = log }
    private var handler: (@Sendable (ChangeNotification) -> Void)?
    func setHandler(_ h: (@Sendable (ChangeNotification) -> Void)?) {
        lock.lock()
        handler = h
        lock.unlock()
    }
    private var dnsHandler: (@Sendable (DNSPush) -> Void)?
    func setDNSHandler(_ h: (@Sendable (DNSPush) -> Void)?) {
        lock.lock()
        dnsHandler = h
        lock.unlock()
    }
    /// The DNS stream (`subscribeToDNS`). A push that does not decode, or that is far larger than the service sends, is ignored and logged.
    func dnsDidUpdate(payload: Data) {
        guard payload.count <= 2 * 1024 * 1024, let push = try? WireCoding.decoder.decode(DNSPush.self, from: payload) else {
            log.error(.ipc, "Ignored an unreadable DNS update from the service (\(payload.count) bytes)")
            return
        }
        lock.lock()
        let h = dnsHandler
        lock.unlock()
        h?(push)
    }
    func serviceDidChange(payload: Data) {
        guard payload.count <= 64 * 1024, let note = try? WireCoding.decoder.decode(ChangeNotification.self, from: payload) else {
            log.error(.ipc, "Ignored an unreadable change notice from the service (\(payload.count) bytes)")
            return
        }
        lock.lock()
        let h = handler
        lock.unlock()
        h?(note)
    }
}
