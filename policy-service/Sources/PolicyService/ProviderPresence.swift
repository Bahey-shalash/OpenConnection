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
        /// What each proxy connection runs with, in the order the connections first said so. While a proxy changes its settings the new engine's
        /// connection is there beside the old one, and the newest is the one that answers.
        var proxySettings: [(connection: UUID, fingerprint: String)] = []
        /// The state of the rules a DNS proxy last said it answers by.
        var followedRevision: String?
    }
    private let state = Mutex(State())
    private let changes: ServiceChangeHub?
    /// Runs when macOS may still hand out names that were looked up under other circumstances: after the proxy came on, and after it took
    /// over changed rules.
    private let systemNamesOutdated: (@Sendable () -> Void)?
    init(changes: ServiceChangeHub?, systemNamesOutdated: (@Sendable () -> Void)? = nil) {
        self.changes = changes
        self.systemNamesOutdated = systemNamesOutdated
    }

    public func isConnected(_ provider: Provider) -> Bool {
        state.withLock { provider == .filter ? !$0.filters.isEmpty : !$0.proxies.isEmpty }
    }
    /// The fingerprint of the settings the DNS proxy runs with, or nil while none is connected or none said.
    public var dnsProxySettingsFingerprint: String? { state.withLock { $0.proxySettings.last?.fingerprint } }
    /// The proxy on this connection said which settings it runs with. The app shows encryption as on because of this alone, so it hears of a change.
    func runs(settings fingerprint: String?, on connection: UUID) {
        guard let fingerprint, fingerprint.utf8.count <= 128 else { return }
        let changed = state.withLock { state in
            let before = state.proxySettings.last?.fingerprint
            if let known = state.proxySettings.firstIndex(where: { $0.connection == connection }) {
                state.proxySettings[known].fingerprint = fingerprint
            } else if state.proxies.contains(connection) {
                state.proxySettings.append((connection, fingerprint))
            }
            return before != state.proxySettings.last?.fingerprint
        }
        if changed { changes?.publish(.filterVerification) }
    }
    /// The proxy said which state of the rules it answers by (`DNSMetricsReport.followedBlockingRevision`). macOS keeps the answer for a blocked
    /// name for up to a minute and gives it to every program, so a site allowed meanwhile would stay unreachable that long. It is told to
    /// forget only now: while the proxy still went by the old rules, macOS would have asked again and kept the old answer once more.
    func follows(blockingRevision revision: String?) {
        guard let revision, revision.utf8.count <= 128 else { return }
        let before = state.withLock { state in
            defer { state.followedRevision = revision }
            return state.followedRevision
        }
        if let before, before != revision { systemNamesOutdated?() }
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
            state.proxySettings.removeAll { $0.connection == connection }
        }
    }
    /// Announces only that a provider came or went or that other DNS settings are in use, not each connection of one that is there already.
    private func change(_ edit: (inout State) -> Void) {
        let (changed, proxyCame) = state.withLock { state in
            let before = (state.filters.isEmpty, state.proxies.isEmpty, state.proxySettings.last?.fingerprint)
            edit(&state)
            return (before != (state.filters.isEmpty, state.proxies.isEmpty, state.proxySettings.last?.fingerprint), before.1 && !state.proxies.isEmpty)
        }
        guard changed else { return }
        Log.info(.filter, "Providers connected: filter \(isConnected(.filter)), DNS proxy \(isConnected(.dnsProxy))")
        if proxyCame { systemNamesOutdated?() }
        changes?.publish(.filterVerification)
    }
}
