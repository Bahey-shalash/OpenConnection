import Clocks
import Foundation
import PolicyWire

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

    /// The composition root of the extension: the one live clock is built here and shared by the sender's deadline and the relay's loop.
    static func fromBundle(_ bundle: Bundle = .main, clock: any WallClock = SystemClock()) throws -> EndpointSecurityRuntime {
        let sender = try XPCLifecycleSender.fromBundle(bundle, clock: clock)
        return EndpointSecurityRuntime(
            source: ESProcessLifecycleSource(), relay: ProcessLifecycleRelay(sender: sender, clock: clock), onStop: { sender.invalidate() })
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
