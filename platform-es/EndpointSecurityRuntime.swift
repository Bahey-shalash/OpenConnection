import Foundation
import PolicyService

/// Wires a source to the relay. `fromBundle()` is what the extension's entry point calls.
final class EndpointSecurityRuntime: @unchecked Sendable {
    let source: any ProcessLifecycleSource
    let relay: ProcessLifecycleRelay
    private let onStop: () -> Void
    private let lock = NSLock()
    private var running = false

    init(source: any ProcessLifecycleSource, relay: ProcessLifecycleRelay, onStop: @escaping () -> Void = {}) {
        self.source = source
        self.relay = relay
        self.onStop = onStop
    }

    static func fromBundle(_ bundle: Bundle = .main) throws -> EndpointSecurityRuntime {
        let sender = try XPCLifecycleSender.fromBundle(bundle)
        return EndpointSecurityRuntime(source: ESProcessLifecycleSource(), relay: ProcessLifecycleRelay(sender: sender), onStop: { sender.invalidate() })
    }

    /// Starts the relay, then the source. If the source cannot start (no entitlement, no approval), the relay is stopped again and
    /// the error is thrown: a half-started extension never reports a lifecycle it is not watching.
    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { throw ProcessLifecycleSourceError.alreadyStarted }
        relay.start()
        do { try source.start { [relay] event in relay.submit(event) } } catch {
            relay.stop()
            throw error
        }
        running = true
    }
    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        guard wasRunning else { return }
        source.stop()
        relay.stop()
        onStop()
    }
}
