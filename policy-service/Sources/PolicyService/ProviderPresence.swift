import Foundation
import PolicyWire
import Synchronization

/// Which of the two providers are connected right now, told by the calls their connections make. The app may only say that connections or
/// names are checked while this says so: that macOS lists an extension as active, or that a setting is on, does not prove it.
public final class ProviderPresence: Sendable {
    public enum Provider: Sendable { case filter, dnsProxy }
    private struct State {
        var filters = Set<UUID>()
        var proxies = Set<UUID>()
    }
    private let state = Mutex(State())
    private let changes: ServiceChangeHub?
    private let dnsProxyConnected: (@Sendable () -> Void)?
    init(changes: ServiceChangeHub?, dnsProxyConnected: (@Sendable () -> Void)? = nil) {
        self.changes = changes
        self.dnsProxyConnected = dnsProxyConnected
    }

    public func isConnected(_ provider: Provider) -> Bool {
        state.withLock { provider == .filter ? !$0.filters.isEmpty : !$0.proxies.isEmpty }
    }
    /// The connection made a call only this provider makes. Runs for every call, so a known connection costs one lookup.
    func saw(_ provider: Provider, on connection: UUID) {
        change { state in
            if provider == .filter { state.filters.insert(connection) } else { state.proxies.insert(connection) }
        }
    }
    func ended(_ connection: UUID) {
        change { state in
            state.filters.remove(connection)
            state.proxies.remove(connection)
        }
    }
    /// Announces only that a provider came or went, not each connection of one that is there already.
    private func change(_ edit: (inout State) -> Void) {
        let (changed, proxyCame) = state.withLock { state in
            let before = (state.filters.isEmpty, state.proxies.isEmpty)
            edit(&state)
            return (before != (state.filters.isEmpty, state.proxies.isEmpty), before.1 && !state.proxies.isEmpty)
        }
        guard changed else { return }
        Log.info(.filter, "Providers connected: filter \(isConnected(.filter)), DNS proxy \(isConnected(.dnsProxy))")
        if proxyCame { dnsProxyConnected?() }
        changes?.publish(.filterVerification)
    }
}
