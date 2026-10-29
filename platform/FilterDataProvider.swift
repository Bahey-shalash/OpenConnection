import Clocks
import Foundation
import Network
import NetworkExtension
import Darwin
import PolicyWire

/// A one-shot, cancellable timer on a `WallClock` whose action runs on a dispatch queue: the clock-driven form of
/// `queue.asyncAfter(deadline:execute:)` with a `DispatchWorkItem`. The deadline is read when the timer is made, not when its
/// task first runs, so a test clock that moves right after scheduling still fires it. After `cancel()` the action never runs.
final class ClockTimer: @unchecked Sendable {
    private let item: DispatchWorkItem
    private let task: Task<Void, Never>

    init(after delay: TimeInterval, clock: any WallClock, queue: DispatchQueue, _ action: @escaping @Sendable () -> Void) {
        let item = DispatchWorkItem(block: action)
        let deadline = clock.uptime() + delay
        self.item = item
        task = Task {
            do { try await clock.sleep(untilUptime: deadline) } catch { return }
            queue.async(execute: item)
        }
    }

    func cancel() {
        item.cancel()
        task.cancel()
    }
}

/// Original platform boundary. Hostnames asserted by apps are never promoted to DNS-verified names.
struct CapturedEndpoint: Codable, Sendable {
    let host: String
    let port: UInt16
}
struct CapturedFlow: Codable, Sendable {
    enum Direction: String, Codable, Sendable { case incoming, outgoing, unknown }
    enum Transport: String, Codable, Sendable { case tcp, udp, icmp, other }
    let id: UUID
    let sourceAppAuditToken: Data?
    let sourceProcessAuditToken: Data?
    let direction: Direction
    let transport: Transport
    let socketFamily: Int32
    let socketType: Int32
    let socketProtocol: Int32
    let local: CapturedEndpoint?
    let remote: CapturedEndpoint?
    let assertedHostname: String?
    let observedAt: Date

    init(
        id: UUID, sourceAppAuditToken: Data?, sourceProcessAuditToken: Data?, direction: Direction, transport: Transport, socketFamily: Int32,
        socketType: Int32, socketProtocol: Int32, local: CapturedEndpoint? = nil, remote: CapturedEndpoint?, assertedHostname: String? = nil,
        observedAt: Date
    ) {
        self.id = id
        self.sourceAppAuditToken = sourceAppAuditToken
        self.sourceProcessAuditToken = sourceProcessAuditToken
        self.direction = direction
        self.transport = transport
        self.socketFamily = socketFamily
        self.socketType = socketType
        self.socketProtocol = socketProtocol
        self.local = local
        self.remote = remote
        self.assertedHostname = assertedHostname
        self.observedAt = observedAt
    }

    @available(macOS 15.4, *)
    init(_ flow: NEFilterSocketFlow, observedAt: Date) {
        id = flow.identifier
        sourceAppAuditToken = flow.sourceAppAuditToken
        sourceProcessAuditToken = flow.sourceProcessAuditToken
        switch flow.direction {
        case .inbound: direction = .incoming
        case .outbound: direction = .outgoing
        default: direction = .unknown
        }
        switch flow.socketProtocol {
        case IPPROTO_TCP: transport = .tcp
        case IPPROTO_UDP: transport = .udp
        case IPPROTO_ICMP, IPPROTO_ICMPV6: transport = .icmp
        default: transport = .other
        }
        socketFamily = flow.socketFamily
        socketType = flow.socketType
        socketProtocol = flow.socketProtocol
        local = Self.endpoint(flow.localFlowEndpoint, socketFamily: flow.socketFamily)
        remote = Self.endpoint(flow.remoteFlowEndpoint, socketFamily: flow.socketFamily)
        assertedHostname = flow.remoteHostname
        self.observedAt = observedAt
    }

    /// A dual-stack IPv6 socket holds an IPv4 peer as IPv4-mapped (`::ffff:a.b.c.d`), but Network reports it as IPv4. Restore
    /// the socket's form so the envelope's family check passes; the envelope hands the policy the IPv4 address (BUG-PLAT-03).
    @available(macOS 15.4, *)
    static func endpoint(_ endpoint: Network.NWEndpoint?, socketFamily: Int32) -> CapturedEndpoint? {
        guard let endpoint, case let .hostPort(host, port) = endpoint else { return nil }
        guard socketFamily == AF_INET6, case let .ipv4(address) = host else { return CapturedEndpoint(host: String(describing: host), port: port.rawValue) }
        return CapturedEndpoint(host: "::ffff:" + String(describing: IPv4Address(address.rawValue) ?? address), port: port.rawValue)
    }
}

enum BridgeVerdict: Equatable, Sendable { case allow, deny }

/// Every way a flow can end in the filter without a policy decision from the service (DIP-PLAT-03). `FailMode` decides each one.
enum NoDecision: String, CaseIterable, Sendable {
    /// F02: the flow is not an `NEFilterSocketFlow`, so it has no audit token or endpoints to decide on or to report.
    case notASocketFlow
    /// F01, F10: the provider is not started or is being stopped; the framework owns the flow.
    case providerStopped
    /// F01: no bridge is running: the service is not reachable yet, or a failed bridge is not replaced yet.
    case noBridge
    /// F09: the running bridge lost its service; the provider lets go of the flows it still holds.
    case bridgeFailed
    /// F07: the connection to the service broke (invalidated, interrupted, a proxy error) while the flow waited.
    case transportError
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
/// from the `settings.general.filterFailMode` setting.
///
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
    init(_ setting: FilterFailMode) { self.setting = setting }
    static let allowAlways = FailMode(.allow)

    func verdict(for situation: NoDecision) -> BridgeVerdict {
        switch (setting, situation) {
        case (_, .notASocketFlow), (_, .providerStopped): .allow
        case (.denyAll, _): .deny
        case (.denyOnOverload, .pendingFull), (.denyOnOverload, .trackedFull): .deny
        default: .allow
        }
    }
}

/// The fail mode the filter learned last and the flows without a decision since its last report, shared by the provider and its
/// bridge. The provider keeps it when the bridge goes, because the cases the mode governs include a service that can no longer answer.
/// The mode is `allow` until the bridge first learns one (`ProviderRPC.filterAvailability`); it lives in memory only, so a restarted
/// extension is `allow` again until the service answers once.
final class FailModeState: @unchecked Sendable {
    private let lock = NSLock()
    private var mode = FailMode.allowAlways
    private var unreported = FilterAvailabilityReport()
    private var overloads: UInt64 = 0

    var current: FailMode { lock.withLock { mode } }
    /// The counts not yet acknowledged by the service.
    var counts: FilterAvailabilityReport { lock.withLock { unreported } }

    /// The setting the service answered. A change is logged.
    func learn(_ setting: FilterFailMode) {
        let changed = lock.withLock { () -> Bool in
            guard mode.setting != setting else { return false }
            mode = FailMode(setting)
            return true
        }
        if changed { Log.notice(.filter, "fail mode for flows without a policy decision: \(setting.rawValue)") }
    }

    /// The verdict for one flow that ends in `situation`, counted for the next report. Overload is also logged, at the 1st, 2nd, 4th,
    /// 8th, ... such flow, so it shows in the log without flooding it.
    func verdict(for situation: NoDecision) -> BridgeVerdict {
        let (verdict, logOverload) = lock.withLock { () -> (BridgeVerdict, UInt64?) in
            let verdict = mode.verdict(for: situation)
            unreported.withoutDecision = Self.add(unreported.withoutDecision, 1)
            if verdict == .deny { unreported.denied = Self.add(unreported.denied, 1) }
            guard situation.isOverload else { return (verdict, nil) }
            unreported.overloaded = Self.add(unreported.overloaded, 1)
            overloads = Self.add(overloads, 1)
            return (verdict, overloads & (overloads - 1) == 0 ? overloads : nil)
        }
        if let logOverload {
            Log.error(
                .filter,
                "flow \(verdict == .allow ? "allowed" : "denied") without a policy decision: \(situation.rawValue) (\(logOverload) overloaded so far)")
        }
        return verdict
    }

    /// Takes the counts for a report; `restore` puts them back when the report did not arrive.
    func takeReport() -> FilterAvailabilityReport {
        lock.withLock {
            defer { unreported = FilterAvailabilityReport() }
            return unreported
        }
    }
    func restore(_ report: FilterAvailabilityReport) {
        lock.withLock {
            unreported.withoutDecision = Self.add(unreported.withoutDecision, report.withoutDecision)
            unreported.overloaded = Self.add(unreported.overloaded, report.overloaded)
            unreported.denied = Self.add(unreported.denied, report.denied)
        }
    }
    private static func add(_ total: UInt64, _ more: UInt64) -> UInt64 {
        let (sum, overflow) = total.addingReportingOverflow(more)
        return overflow ? .max : sum
    }
}

/// Implement with authenticated IPC to a local policy service. The service resolves audit tokens
/// to code identity and user ownership, then evaluates PolicyCore and presents asks in the user agent.
/// It must bind responses to the request UUID, enforce caller authorization and never trust a path,
/// UID, hostname or signature state supplied by an untrusted UI client.
protocol DecisionBridge: AnyObject {
    func start(completion: @escaping (Error?) -> Void)
    /// Nonblocking. Completion may arrive on any queue; the adapter serializes and deduplicates it. A case decided without the
    /// service should complete before `decide` returns, so `handleNewFlow` returns it instead of pausing the flow.
    /// An interactive ask completes only when resolved, canceled or denied by service policy.
    func decide(_ flow: CapturedFlow, completion: @escaping (BridgeVerdict) -> Void)
    func cancel(flowID: UUID)
    func report(flowID: UUID, disposition: BridgeVerdict, sent: UInt64, received: UInt64, closed: Bool, observedAt: Date)
    func stop()
    /// Called once if a started bridge loses its service, at once if that happened before the handler was set.
    /// Its pending flows have already been completed with the fail mode's verdict.
    func setFailureHandler(_ handler: @escaping (Error) -> Void)
}

/// Compile-checked system-extension provider scaffold. This base implementation deliberately
/// cannot start until an authenticated DecisionBridge implementation is supplied by a subclass.
@available(macOS 15.4, *)
class FilterDataProvider: NEFilterDataProvider {
    private struct Pending {
        let flow: NEFilterSocketFlow
        let timeout: ClockTimer
        /// `handleNewFlow` has returned `.pause()` for the flow. Before that a verdict is kept here for `handleNewFlow` to
        /// return itself, because a flow resumed before it was paused could stay paused with nothing to resume it (BUG-PLAT-05).
        var paused = false
        var early: BridgeVerdict?
    }
    private let state = DispatchQueue(label: "local.originalfirewall.flow-decisions")
    /// The extension's clock for the flow timers, the reconnect delay and the timestamps of captured flows and reports. The OS creates
    /// this class, so the live clock is the default and a test (or a subclass's init) replaces it before `startFilter`.
    var clock: any WallClock = SystemClock()
    private var bridge: DecisionBridge?
    private var pending: [UUID: Pending] = [:]
    private var stopping = true
    private let maximumPending = 256
    /// Seconds between attempts to reach the policy service while it is unavailable (grows to the maximum).
    private var reconnectDelay: TimeInterval = 2
    private let maximumReconnectDelay: TimeInterval = 30
    private var reconnectScheduled = false
    /// The fail mode and its counts. A bridge made by `makeBridge` learns the mode into it and reports the counts from it.
    let failMode = FailModeState()

    func makeBridge() throws -> DecisionBridge {
        throw NSError(
            domain: "OriginalFirewall.Configuration", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Authenticated local policy bridge is not configured."])
    }

    /// Starts filtering even when the policy service is not reachable yet: until a bridge connects, every flow gets the fail mode's
    /// verdict for `noBridge` (allow until a mode is learned) and the provider keeps trying to connect. Only a missing configuration
    /// fails the start.
    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        do { _ = try makeBridge() } catch {
            completionHandler(error)
            return
        }
        state.async {
            self.stopping = false
            self.reconnectDelay = 2
        }
        // The OS routes new socket flows here; no payload inspection is requested.
        let settings = NEFilterSettings(rules: [], defaultAction: .filterData)
        apply(settings) { [weak self] error in
            guard let self else {
                completionHandler(XPCBridgeError.stopped)
                return
            }
            if let error {
                self.state.async { self.stopping = true }
                completionHandler(error)
                return
            }
            completionHandler(nil)
            self.state.async { self.connectBridge() }
        }
    }

    /// Runs on state. Creates and starts a bridge; on failure schedules another attempt.
    private func connectBridge() {
        guard !stopping, bridge == nil else { return }
        let candidate: DecisionBridge
        do { candidate = try makeBridge() } catch {
            scheduleReconnect()
            return
        }
        candidate.start { [weak self] error in
            guard let self else {
                candidate.stop()
                return
            }
            self.state.async {
                guard !self.stopping, self.bridge == nil, error == nil else {
                    candidate.stop()
                    if error != nil { self.scheduleReconnect() }
                    return
                }
                self.bridge = candidate
                self.reconnectDelay = 2
                candidate.setFailureHandler { [weak provider = self, weak failed = candidate] _ in
                    provider?.state.async {
                        guard let self = provider, let failed, self.bridge === failed else { return }
                        self.bridge = nil
                        // Flows this provider is still holding are resumed by the bridge's own completions; anything left
                        // gets the fail mode's verdict here.
                        for (id, entry) in self.pending where entry.early == nil {
                            self.finish(id, verdict: self.failMode.verdict(for: .bridgeFailed), cancelRequest: false)
                        }
                        self.scheduleReconnect()
                    }
                }
            }
        }
    }
    private func scheduleReconnect() {
        guard !stopping, !reconnectScheduled else { return }
        reconnectScheduled = true
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, maximumReconnectDelay)
        _ = ClockTimer(after: delay, clock: clock, queue: state) { [weak self] in
            guard let self else { return }
            self.reconnectScheduled = false
            self.connectBridge()
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        state.async {
            self.stopping = true
            // Do not resume flows after provider teardown starts. The framework owns their lifetime.
            for (id, entry) in self.pending {
                entry.timeout.cancel()
                self.bridge?.cancel(flowID: id)
            }
            self.pending.removeAll()
            self.bridge?.stop()
            self.bridge = nil
            completionHandler()
        }
    }

    private enum Admission {
        case held(DecisionBridge)
        case refused(NoDecision)
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        // A flow this provider cannot hand to a working policy service gets the fail mode's verdict at once and is never paused.
        guard let socket = flow as? NEFilterSocketFlow else { return Self.unreportedVerdict(failMode.verdict(for: .notASocketFlow)) }
        let captured = CapturedFlow(socket, observedAt: clock.now())
        let admission = state.sync { () -> Admission in
            guard !stopping else { return .refused(.providerStopped) }
            guard let bridge else { return .refused(.noBridge) }
            guard pending.count < maximumPending else { return .refused(.pendingFull) }
            guard pending[captured.id] == nil else { return .refused(.duplicateFlow) }
            // Apple's SDK documents a 10-second UDP pause limit. Leave a two-second margin.
            let expiry = ClockTimer(after: captured.transport == .tcp ? 30 : 8, clock: clock, queue: state) { [weak self] in
                guard let self, !self.stopping, self.pending[captured.id] != nil else { return }
                self.finish(captured.id, verdict: self.failMode.verdict(for: .silentService), cancelRequest: true)
            }
            pending[captured.id] = Pending(flow: socket, timeout: expiry)
            return .held(bridge)
        }
        let bridge: DecisionBridge
        switch admission {
        case .refused(let situation): return Self.unreportedVerdict(failMode.verdict(for: situation))
        case .held(let held): bridge = held
        }
        // All IPC is asynchronous. Never block the NetworkExtension callback waiting for a user. The bridge answers the cases it
        // decides at once (not running, table full, no envelope) before `decide` returns, so they are returned below.
        bridge.decide(captured) { [weak self] verdict in
            guard let self else { return }
            self.state.async { self.finish(captured.id, verdict: verdict, cancelRequest: false) }
        }
        return state.sync { () -> NEFilterNewFlowVerdict in
            // Removed by a stop: the framework owns the flow, and nothing would resume a paused one.
            guard var entry = pending[captured.id] else { return Self.unreportedVerdict(failMode.verdict(for: .providerStopped)) }
            guard let verdict = entry.early else {
                entry.paused = true
                pending[captured.id] = entry
                return .pause()
            }
            pending[captured.id] = nil
            entry.timeout.cancel()
            if verdict == .deny { bridge.report(flowID: captured.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: clock.now()) }
            return Self.newFlowVerdict(verdict)
        }
    }

    override func handle(_ report: NEFilterReport) {
        guard let flow = report.flow, report.event == .statistics || report.event == .flowClosed else { return }
        let disposition: BridgeVerdict
        switch report.action {
        case .allow: disposition = .allow
        case .drop: disposition = .deny
        default: return
        }
        // These counters come from the OS report, never from an estimate of captured payload.
        let sent = UInt64(report.bytesOutboundCount)
        let received = UInt64(report.bytesInboundCount)
        let closed = report.event == .flowClosed
        let observedAt = clock.now()
        state.async {
            guard !self.stopping else { return }
            self.bridge?.report(flowID: flow.identifier, disposition: disposition, sent: sent, received: received, closed: closed, observedAt: observedAt)
        }
    }

    /// Runs exclusively on state. Late and duplicate service responses have no effect.
    private func finish(_ id: UUID, verdict: BridgeVerdict, cancelRequest: Bool) {
        guard !stopping, var entry = pending[id] else { return }
        if cancelRequest { bridge?.cancel(flowID: id) }
        guard entry.paused else {
            // `handleNewFlow` has not returned yet: it returns the first verdict itself.
            if entry.early == nil { entry.early = verdict }
            pending[id] = entry
            return
        }
        pending[id] = nil
        entry.timeout.cancel()
        resumeFlow(entry.flow, with: Self.newFlowVerdict(verdict))
        // A flow dropped before its first byte gets no statistics or close report from the OS, so the history would never
        // see it. Report the denial here as a closed flow with no traffic.
        if verdict == .deny { bridge?.report(flowID: id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: clock.now()) }
    }
    /// The verdict for a flow the service never saw: no statistics are asked for, because there is no admission to report against.
    private static func unreportedVerdict(_ verdict: BridgeVerdict) -> NEFilterNewFlowVerdict { verdict == .allow ? .allow() : .drop() }
    private static func newFlowVerdict(_ verdict: BridgeVerdict) -> NEFilterNewFlowVerdict {
        let result: NEFilterNewFlowVerdict = verdict == .allow ? .allow() : .drop()
        result.shouldReport = true
        result.statisticsReportFrequency = .low
        return result
    }
}
