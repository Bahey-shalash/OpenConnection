import Foundation
import PolicyCore
import PolicyWire
import Synchronization

// Seams for subscription management and filter verification. Original design. Their wire types are in PolicyWire
// (`ManagementWire.swift`).

/// Implemented by the host (the daemon wraps `SubscriptionUpdater` and its scheduler). Errors are
/// `ServiceReplyError` or `PolicyError` (invalid input).
public protocol SubscriptionManaging: Sendable {
    func list() async throws -> [SubscriptionInfo]
    func storeStatus() async throws -> SubscriptionStoreStatus
    func add(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo
    func remove(id: String, deleteRules: Bool) async throws
    func setActive(id: String, active: Bool) async throws -> SubscriptionInfo
    func setInterval(id: String, seconds: Double) async throws -> SubscriptionInfo
    func update(id: String, force: Bool) async throws -> SubscriptionUpdateResult
}

/// Cross-checks provider reports against the service's own decisions when the setting is on. It only observes: the
/// refusals that already existed stay, the verifier never turns a refused report into an accepted one.
public final class FilterVerifier: Sendable {
    private struct State {
        var enabled = false
        var checked: UInt64 = 0
        var mismatches: UInt64 = 0
        var recent: [FilterMismatch] = []
        let changes: ServiceChangeHub?
        /// One flag per flow and kind, so a provider that repeats a report does not inflate the count.
        var flagged = Set<String>()
        /// The filter's reports of flows without a policy decision (`recordAvailability`), kept whether checking is on or off.
        var availability: FilterAvailabilityTotals?
    }
    private let state: Mutex<State>
    public let presence: ProviderPresence
    /// `systemNamesOutdated`: see `ProviderPresence`.
    public init(changes: ServiceChangeHub? = nil, systemNamesOutdated: (@Sendable () -> Void)? = nil) {
        state = Mutex(State(changes: changes))
        presence = ProviderPresence(changes: changes, systemNamesOutdated: systemNamesOutdated)
    }
    public func setEnabled(_ value: Bool) { state.withLock { $0.enabled = value } }
    public var isEnabled: Bool { state.withLock { $0.enabled } }
    public var mismatchCount: UInt64 { state.withLock { $0.mismatches } }
    public func status() -> FilterVerificationStatus {
        state.withLock { state in
            FilterVerificationStatus(
                enabled: state.enabled, reportsChecked: state.checked, mismatchCount: state.mismatches, recent: state.recent,
                availability: state.availability, filterConnected: presence.isConnected(.filter), dnsProxyConnected: presence.isConnected(.dnsProxy),
                dnsProxySettingsFingerprint: presence.dnsProxySettingsFingerprint)
        }
    }
    /// One `FilterAvailabilityReport`: adds its counts and remembers the mode the filter was told. Overload is logged and announced
    /// (`.filterVerification`), so the app can show it; a report that changes nothing but the time is not announced.
    func recordAvailability(_ report: FilterAvailabilityReport, failMode: FilterFailMode, at: Date) {
        let hub = state.withLock { state -> ServiceChangeHub? in
            var totals = state.availability ?? FilterAvailabilityTotals(failMode: failMode)
            let changed =
                state.availability == nil || totals.failMode != failMode || totals.savedStatePending != report.savedStatePending
                || report.withoutDecision > 0 || report.overloaded > 0 || report.denied > 0
            totals.failMode = failMode
            func add(_ total: UInt64, _ more: UInt64) -> UInt64 {
                let (sum, overflow) = total.addingReportingOverflow(more)
                return overflow ? .max : sum
            }
            totals.withoutDecision = add(totals.withoutDecision, report.withoutDecision)
            totals.overloaded = add(totals.overloaded, report.overloaded)
            totals.denied = add(totals.denied, report.denied)
            totals.lastReportAt = at
            totals.savedStatePending = report.savedStatePending
            state.availability = totals
            return changed ? state.changes : nil
        }
        if report.overloaded > 0 {
            Log.error(.filter, "Filter overloaded: \(report.overloaded) flow(s) met a full table (fail mode \(failMode.rawValue))")
        }
        hub?.publish(.filterVerification)
    }
    /// One provider report: what the service had decided (nil while pending or unknown) against what was reported.
    func check(flowID: String, admitted: Bool, decided: Action?, reported: Action, at: Date) {
        let kind: FilterMismatchKind?
        if !admitted {
            kind = .unknownFlow
        } else if reported == .allow, decided != .allow {
            kind = .allowedWithoutAllowDecision
        } else if reported == .deny, decided == .allow {
            kind = .deniedAllowedFlow
        } else {
            kind = nil
        }
        let hub = state.withLock { state -> ServiceChangeHub? in
            guard state.enabled else { return nil }
            state.checked += 1
            guard let kind, state.flagged.insert(flowID + "|" + kind.rawValue).inserted else { return nil }
            if state.flagged.count > 20_000 {
                state.flagged.removeAll()
                state.flagged.insert(flowID + "|" + kind.rawValue)
            }
            state.mismatches += 1
            state.recent.append(FilterMismatch(flowID: flowID, kind: kind, decided: decided, reported: reported, at: at))
            if state.recent.count > 20 { state.recent.removeFirst(state.recent.count - 20) }
            return state.changes
        }
        if hub != nil, let kind { Log.error(.filter, "Filter verification mismatch: \(kind.rawValue)") }
        hub?.publish(.filterVerification)
    }
}
