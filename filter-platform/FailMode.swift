import Foundation
import Synchronization
import PolicyWire

/// The two verdicts the filter applies to a flow.
enum BridgeVerdict: Equatable, Sendable { case allow, deny }

/// What a flow gets, and whether the service decided it. A flow the fail mode let through is asked about again (`RunningFlow.undecided`).
struct FlowAnswer: Equatable, Sendable {
    let verdict: BridgeVerdict
    var isDecided = true
    static let allow = FlowAnswer(verdict: .allow)
    static let deny = FlowAnswer(verdict: .deny)
    static func undecided(_ verdict: BridgeVerdict) -> FlowAnswer { FlowAnswer(verdict: verdict, isDecided: false) }
}

/// Every way a flow can end in the filter without a policy decision from the service (DIP-PLAT-03). `FailMode` decides each one.
enum NoDecision: String, CaseIterable, Sendable {
    /// F02: the flow is not an `NEFilterSocketFlow`, so it has no audit token or endpoints to decide on or to report.
    case notASocketFlow
    /// F01, F10: the provider is not started or is being stopped; the framework owns the flow.
    case providerStopped
    /// F01: no bridge is running, and the time flows wait for one in this outage is over, or 256 of them wait already.
    case noBridge
    /// F09: the flow waited for the service to come back until that time was over.
    case bridgeFailed
    /// The same flow identifier is already waiting.
    case duplicateFlow
    /// F03, F04: 256 flows are already waiting for a decision (the provider's table or the bridge's).
    case pendingFull
    /// The bridge tracks 10,000 flows (waiting plus decided and still reporting).
    case trackedFull
    /// F05: the flow's facts cannot become a `ProviderFlowEnvelope` (K09).
    case noEnvelope
    /// The envelope does not encode, or encodes to more than 64 KiB.
    case encodeFailed
    /// F07: the service refused the flow (an error reply to `evaluate` or `poll`).
    case admissionRejected
    /// F07, X32: the reply is missing, over 64 KiB, not JSON, or not a decision for this flow.
    case malformedReply
    /// F08: no answer before the deadline (the bridge's 29 s and 7 s, or the provider's backstop at 30 s and 8 s), and no open alert.
    case silentService

    /// The table is full: a load the filter cannot hold, which an ordinary process can cause by opening connections (DIP-PLAT-03).
    var isOverload: Bool { self == .pendingFull || self == .trackedFull }
}

/// The filter's one policy for flows without a decision (owner decision 1, 29 October 2026): each `NoDecision` gets allow or deny
/// from the `settings.general.filterFailMode` setting, and from the protection the service last reported (F-02).
///
/// - `closed` (Block Everything or Silent Deny in force): every situation denies, except that a provider that is not started or is
///   stopping has been turned off, so the framework owns its flows and nothing is enforced. A closed state is never allowed by a setting.
/// - `open` and `ask` (Silent Allow, or the interactive mode, which cannot ask while the service is away) follow the setting below.
/// - `allow` (the default, and the mode until the filter learned one): every situation allows, as since the 27 October 2026 outage,
///   when failing closed blocked every connection on the machine while the service was down.
/// - `denyOnOverload`: only `pendingFull` and `trackedFull` deny, so opening connections faster than they are decided no longer lets
///   later flows of every process through; a dead or broken service still allows.
/// - `denyAll`: every situation denies except two that always allow. A flow that is not a socket flow carries nothing to decide on
///   and nothing the history could show, and macOS hands this provider only socket flows. A provider that is not started or is
///   stopping has been turned off: the framework owns its flows, and its mode must not outlive it.
/// - A mode this build does not know (`FilterFailMode.unknown`) is `allow`.
struct FailMode: Equatable, Sendable {
    let setting: FilterFailMode
    let protection: FilterProtection
    init(_ setting: FilterFailMode, protection: FilterProtection = .open) {
        self.setting = setting
        self.protection = protection
    }
    static let allowAlways = FailMode(.allow)

    func verdict(for situation: NoDecision) -> BridgeVerdict {
        switch (protection, setting, situation) {
        case (_, _, .providerStopped): .allow
        case (.closed, _, _): .deny
        case (_, _, .notASocketFlow): .allow
        case (_, .denyAll, _): .deny
        case (_, .denyOnOverload, .pendingFull), (_, .denyOnOverload, .trackedFull): .deny
        default: .allow
        }
    }
}

/// The fail mode the filter learned last and the flows without a decision since its last report, shared by the provider and its
/// bridge. The provider keeps it when the bridge goes, because the cases the mode governs include a service that can no longer answer.
/// The bridge learns the mode from the service (`ProviderRPC.filterAvailability`). It is kept in `SavedFailMode`, so a restarted extension
/// starts with it; without a saved one the mode is `allow` until the service answers once.
final class FailModeState: Sendable {
    private struct State {
        var mode = FailMode.allowAlways
        var unreported = FilterAvailabilityReport()
        var overloads: UInt64 = 0
        /// How often each other situation came up, for the log.
        var seen: [NoDecision: UInt64] = [:]
        /// The owner's answer for a damaged saved state, nil until answered (the filter then allows, and asks the app to ask).
        var damagedDefault: FilterDamagedDefault?
        /// The damaged state started this run, and the owner has not answered yet.
        var savedStatePending = false
        /// The copy on disk is damaged, or the last save failed: the next answer of the service is saved even when it changes nothing.
        var copyIsWrong = false
        /// The same for the owner's answer for a damaged saved state.
        var damagedDefaultIsUnsaved = false
    }
    private let state = Mutex(State())
    private let saved: SavedFailMode?

    init(saved: SavedFailMode? = nil) {
        self.saved = saved
        guard let saved else { return }
        let damagedDefault = saved.loadDamagedDefault()
        state.withLock { $0.damagedDefault = damagedDefault }
        switch saved.load() {
        case .none:
            return
        case .valid(let record):
            state.withLock { $0.mode = FailMode(record.setting, protection: record.protection) }
            Log.notice(.filter, "fail mode for flows without a policy decision, as saved: \(record.setting.rawValue), protection \(record.protection.rawValue)")
        case .damaged:
            // The owner's answer (F-02): allow until the service answers, or block until it does. Until the owner answers the launch question,
            // the default is allow, so the Mac is not cut off while the owner is working. A valid saved closed state denies whatever this is.
            let start = Self.damagedStart(damagedDefault)
            state.withLock {
                $0.mode = start
                $0.savedStatePending = damagedDefault == nil
                $0.copyIsWrong = true
            }
            Log.error(.filter, "starting without a saved filter state: \(damagedDefault?.rawValue ?? "allow, not chosen yet") until the service answers")
        }
    }

    var current: FailMode { state.withLock { $0.mode } }
    /// The counts not yet acknowledged by the service.
    var counts: FilterAvailabilityReport { state.withLock { $0.unreported } }

    /// The owner's answer to the launch question while the saved state is damaged: `allow` or `block` until the service answers.
    static func damagedStart(_ answer: FilterDamagedDefault?) -> FailMode {
        answer == .block ? FailMode(.denyAll, protection: .closed) : FailMode.allowAlways
    }

    /// Whether the damaged state is still waiting for the owner's answer (the app then asks once, at launch).
    var savedStatePending: Bool { state.withLock { $0.savedStatePending } }

    /// The setting and protection the service answered. A nil protection (an answer that carries none) keeps the one in force. A nil
    /// damaged-state answer leaves the saved one (none, until the owner answers). A change is logged and kept for the next start.
    func learn(_ setting: FilterFailMode, protection: FilterProtection? = nil, damagedDefault: FilterDamagedDefault? = nil) {
        let changed = state.withLock { state -> FailMode? in
            let next = FailMode(setting, protection: protection ?? state.mode.protection)
            guard state.mode != next || state.copyIsWrong else { return nil }
            state.mode = next
            state.copyIsWrong = false
            return next
        }
        let damagedChanged = state.withLock { state -> Bool in
            guard let damagedDefault, state.damagedDefault != damagedDefault || state.damagedDefaultIsUnsaved else { return false }
            state.damagedDefault = damagedDefault
            state.damagedDefaultIsUnsaved = false
            state.savedStatePending = false
            return true
        }
        if damagedChanged, let damagedDefault, saved?.saveDamagedDefault(damagedDefault) == false { state.withLock { $0.damagedDefaultIsUnsaved = true } }
        guard let changed else { return }
        Log.notice(.filter, "fail mode for flows without a policy decision: \(setting.rawValue), protection \(changed.protection.rawValue)")
        if saved?.save(SavedFailMode.Record(protection: changed.protection, setting: setting)) == false { state.withLock { $0.copyIsWrong = true } }
    }

    /// The verdict for one flow that ends in `situation`, counted for the next report and logged at the 1st, 2nd, 4th, 8th, ... such flow, so
    /// each reason shows in the log without flooding it.
    func verdict(for situation: NoDecision) -> BridgeVerdict {
        let (verdict, line) = count(situation)
        if let line { Log.error(.filter, line) }
        return verdict
    }
    /// The verdict, and what to log about it now, if anything. The bridge logs `noEnvelope` itself, because it knows the flow's shape.
    func count(_ situation: NoDecision) -> (verdict: BridgeVerdict, line: String?) {
        let (verdict, count) = state.withLock { state -> (BridgeVerdict, UInt64) in
            let verdict = state.mode.verdict(for: situation)
            state.unreported.withoutDecision = Self.add(state.unreported.withoutDecision, 1)
            if verdict == .deny { state.unreported.denied = Self.add(state.unreported.denied, 1) }
            guard situation.isOverload else {
                let seen = Self.add(state.seen[situation] ?? 0, 1)
                state.seen[situation] = seen
                return (verdict, seen)
            }
            state.unreported.overloaded = Self.add(state.unreported.overloaded, 1)
            state.overloads = Self.add(state.overloads, 1)
            return (verdict, state.overloads)
        }
        guard count & (count - 1) == 0, situation != .noEnvelope else { return (verdict, nil) }
        let soFar = situation.isOverload ? "\(count) overloaded so far" : "\(count) so far"
        return (verdict, "flow \(verdict == .allow ? "allowed" : "denied") without a policy decision: \(situation.rawValue) (\(soFar))")
    }

    /// Takes the counts for a report, with whether the owner's answer is still pending; `restore` puts the counts back when the report did
    /// not arrive.
    func takeReport() -> FilterAvailabilityReport {
        state.withLock { state in
            defer { state.unreported = FilterAvailabilityReport() }
            var report = state.unreported
            report.savedStatePending = state.savedStatePending ? true : nil
            return report
        }
    }
    func restore(_ report: FilterAvailabilityReport) {
        state.withLock { state in
            state.unreported.withoutDecision = Self.add(state.unreported.withoutDecision, report.withoutDecision)
            state.unreported.overloaded = Self.add(state.unreported.overloaded, report.overloaded)
            state.unreported.denied = Self.add(state.unreported.denied, report.denied)
        }
    }
    private static func add(_ total: UInt64, _ more: UInt64) -> UInt64 {
        let (sum, overflow) = total.addingReportingOverflow(more)
        return overflow ? .max : sum
    }
}
