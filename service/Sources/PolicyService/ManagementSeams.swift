import Foundation
import PolicyCore
import PolicyWire

// Seams for subscription management and filter verification. Original design. Their wire types are in PolicyWire
// (`ManagementWire.swift`).

/// Implemented by the host (the daemon wraps `SubscriptionUpdater` and its scheduler). Errors are
/// `ServiceReplyError` or `PolicyError` (invalid input).
public protocol SubscriptionManaging: Sendable {
    func list() async throws -> [SubscriptionInfo]
    func add(_ descriptor: SubscriptionDescriptor) async throws -> SubscriptionInfo
    func remove(id: String, deleteRules: Bool) async throws
    func setActive(id: String, active: Bool) async throws -> SubscriptionInfo
    func setInterval(id: String, seconds: Double) async throws -> SubscriptionInfo
    func update(id: String, force: Bool) async throws -> SubscriptionUpdateResult
}

/// Cross-checks provider reports against the service's own decisions when the setting is on. It only observes: the
/// refusals that already existed stay, the verifier never turns a refused report into an accepted one.
public final class FilterVerifier: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var checked: UInt64 = 0
    private var mismatches: UInt64 = 0
    private var recent: [FilterMismatch] = []
    private var changes: ServiceChangeHub?
    /// One flag per flow and kind, so a provider that repeats a report does not inflate the count.
    private var flagged = Set<String>()
    /// The filter's reports of flows without a policy decision (`recordAvailability`), kept whether checking is on or off.
    private var availability: FilterAvailabilityTotals?
    public init(changes: ServiceChangeHub? = nil) { self.changes = changes }
    public func setChangeHub(_ hub: ServiceChangeHub?) {
        lock.lock()
        changes = hub
        lock.unlock()
    }
    public func setEnabled(_ value: Bool) {
        lock.lock()
        enabled = value
        lock.unlock()
    }
    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }
    public var mismatchCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return mismatches
    }
    public func status() -> FilterVerificationStatus {
        lock.lock()
        defer { lock.unlock() }
        return FilterVerificationStatus(enabled: enabled, reportsChecked: checked, mismatchCount: mismatches, recent: recent, availability: availability)
    }
    /// One `FilterAvailabilityReport`: adds its counts and remembers the mode the filter was told. Overload is logged and announced
    /// (`.filterVerification`), so the app can show it; a report that changes nothing but the time is not announced.
    func recordAvailability(_ report: FilterAvailabilityReport, failMode: FilterFailMode, at: Date) {
        lock.lock()
        var totals = availability ?? FilterAvailabilityTotals(failMode: failMode)
        let changed = availability == nil || totals.failMode != failMode || report.withoutDecision > 0 || report.overloaded > 0 || report.denied > 0
        totals.failMode = failMode
        func add(_ total: UInt64, _ more: UInt64) -> UInt64 {
            let (sum, overflow) = total.addingReportingOverflow(more)
            return overflow ? .max : sum
        }
        totals.withoutDecision = add(totals.withoutDecision, report.withoutDecision)
        totals.overloaded = add(totals.overloaded, report.overloaded)
        totals.denied = add(totals.denied, report.denied)
        totals.lastReportAt = at
        availability = totals
        let hub = changed ? changes : nil
        lock.unlock()
        if report.overloaded > 0 {
            Log.error(.filter, "Filter overloaded: \(report.overloaded) flow(s) met a full table (fail mode \(failMode.rawValue))")
        }
        hub?.publish(.filterVerification)
    }
    /// One provider report: what the service had decided (nil while pending or unknown) against what was reported.
    func check(flowID: String, admitted: Bool, decided: Action?, reported: Action, at: Date) {
        lock.lock()
        guard enabled else {
            lock.unlock()
            return
        }
        checked += 1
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
        var hub: ServiceChangeHub?
        if let kind, flagged.insert(flowID + "|" + kind.rawValue).inserted {
            if flagged.count > 20_000 {
                flagged.removeAll()
                flagged.insert(flowID + "|" + kind.rawValue)
            }
            mismatches += 1
            recent.append(FilterMismatch(flowID: flowID, kind: kind, decided: decided, reported: reported, at: at))
            if recent.count > 20 { recent.removeFirst(recent.count - 20) }
            hub = changes
        }
        lock.unlock()
        if hub != nil, let kind { Log.error(.filter, "Filter verification mismatch: \(kind.rawValue)") }
        hub?.publish(.filterVerification)
    }
}
