import Clocks
import Foundation
import NetworkExtension
import PolicyWire

/// Compile-checked system-extension provider scaffold. This base implementation deliberately
/// cannot start until an authenticated DecisionBridge implementation is supplied by a subclass.
///
/// The NetworkExtension adapter (SRP-PLAT-01): it turns OS flows into `CapturedFlow`s and verdicts into `NEFilterNewFlowVerdict`s.
/// `BridgeConnection` decides when to connect, `FlowDecisionTable` which held flow to resume with what, and `FailModeState` the
/// verdict of every flow without a decision. All three live on one serial queue, `state`.
@available(macOS 15.4, *)
class FilterDataProvider: NEFilterDataProvider {
    private let state = DispatchQueue(label: "local.originalfirewall.flow-decisions")
    /// The extension's clock for the flow timers, the reconnect delay and the timestamps of captured flows and reports. The OS creates
    /// this class, so the live clock is the default and a test (or a subclass's init) replaces it before `startFilter`.
    var clock: any WallClock = SystemClock()
    private var connection = BridgeConnection()
    private var pending = FlowDecisionTable<NEFilterSocketFlow>()
    /// What each flow is called everywhere below: macOS uses an identifier again now and then.
    private var names = FlowNames()
    /// The flows that were let through and are still open, so that a later decision can end them. The OS reports every close.
    private var running: [UUID: Running] = [:]
    private struct Running {
        let flow: NEFilterSocketFlow
        /// False for a flow that only the fail mode let through.
        var isDecided: Bool
        /// How often the connected service was asked about it in vain.
        var vainQuestions = 0
    }
    /// The fail mode and its counts. A bridge made by `makeBridge` learns the mode into it and reports the counts from it.
    let failMode: FailModeState

    override init() {
        failMode = FailModeState()
        super.init()
    }
    init(failMode: FailModeState) {
        self.failMode = failMode
        super.init()
    }

    func makeBridge() throws -> DecisionBridge {
        throw NSError(
            domain: "OriginalFirewall.Configuration", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Authenticated local policy bridge is not configured."])
    }

    /// Starts filtering even when the policy service is not reachable yet: until a bridge connects, every flow gets the fail mode's
    /// verdict for `noBridge` (allow until a mode is learned or was saved) and the provider keeps trying to connect. Only a missing configuration
    /// fails the start.
    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        do { _ = try makeBridge() } catch {
            completionHandler(error)
            return
        }
        state.async { self.connection.start() }
        // The OS routes new socket flows here; no payload inspection is requested.
        let settings = NEFilterSettings(rules: [], defaultAction: .filterData)
        let completionHandler = NECompletion(handler: completionHandler)
        apply(settings) { [weak self] error in
            guard let self else {
                completionHandler(XPCBridgeError.stopped)
                return
            }
            if let error {
                self.state.async { self.connection.startFailed() }
                completionHandler(error)
                return
            }
            completionHandler(nil)
            self.state.async { self.connectBridge() }
        }
    }

    /// Runs on state. Creates and starts a bridge; on failure schedules another attempt.
    private func connectBridge() {
        guard connection.canConnect else { return }
        let candidate: DecisionBridge
        do { candidate = try makeBridge() } catch {
            scheduleReconnect()
            return
        }
        candidate.setEndHandler { [weak self] ids in
            guard let self else { return }
            self.state.async { self.end(ids) }
        }
        candidate.start { [weak self] error in
            guard let self else {
                candidate.stop()
                return
            }
            self.state.async {
                guard error == nil, self.connection.accept(candidate) else {
                    candidate.stop()
                    if error != nil { self.scheduleReconnect() }
                    return
                }
                for id in self.running.keys {
                    self.running[id]?.vainQuestions = 0
                    self.readmit(id)
                }
                candidate.setFailureHandler { [weak provider = self, weak failed = candidate] _ in
                    guard let provider, let failed else { return }
                    provider.state.async { provider.bridgeFailed(failed) }
                }
            }
        }
    }
    /// Runs on state. Drops a bridge that lost its service and schedules its replacement.
    private func bridgeFailed(_ failed: any DecisionBridge) {
        guard connection.drop(failed) else { return }
        // Flows this provider is still holding are resumed by the bridge's own completions; anything left gets the fail mode's
        // verdict here.
        for id in pending.unanswered { finish(id, .undecided(failMode.verdict(for: .bridgeFailed)), cancelRequest: false) }
        scheduleReconnect()
    }
    private func scheduleReconnect() {
        guard let delay = connection.scheduleRetry() else { return }
        _ = ClockTimer(after: delay, clock: clock, queue: state) { [weak self] in
            guard let self else { return }
            self.connection.retryFired()
            self.connectBridge()
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        let completionHandler = NECompletion(handler: completionHandler)
        state.async {
            let bridge = self.connection.stop()
            self.running.removeAll()
            // Do not resume flows after provider teardown starts. The framework owns their lifetime.
            for id in self.pending.removeAll() { bridge?.cancel(flowID: id) }
            bridge?.stop()
            completionHandler(())
        }
    }

    private enum Admission {
        case held(DecisionBridge)
        case refused(NoDecision)
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        // A flow this provider cannot hand to a working policy service gets the fail mode's verdict at once and is never paused.
        guard let socket = flow as? NEFilterSocketFlow else { return Self.unreportedVerdict(failMode.verdict(for: .notASocketFlow)) }
        let captured = CapturedFlow(socket, id: state.sync { name(socket) }, observedAt: clock.now())
        let bridge: DecisionBridge
        switch state.sync(execute: { admit(socket, captured) }) {
        case .refused(let situation):
            let verdict = failMode.verdict(for: situation)
            guard verdict == .allow, situation != .providerStopped, situation != .duplicateFlow else { return Self.unreportedVerdict(verdict) }
            state.sync { letThrough(captured.id, socket, isDecided: false) }
            return Self.newFlowVerdict(.allow)
        case .held(let held): bridge = held
        }
        // All IPC is asynchronous. Never block the NetworkExtension callback waiting for a user. The bridge answers the cases it
        // decides at once (not running, table full, no envelope) before `decide` returns, so they are returned below.
        bridge.decide(captured) { [weak self] answer in
            guard let self else { return }
            self.state.async { self.finish(captured.id, answer, cancelRequest: false) }
        }
        return state.sync { () -> NEFilterNewFlowVerdict in
            switch pending.returnFromNewFlow(captured.id) {
            case .pause: return .pause()
            // Removed by a stop: the framework owns the flow, and nothing would resume a paused one.
            case .released: return Self.unreportedVerdict(failMode.verdict(for: .providerStopped))
            case .verdict(let answer):
                if answer.verdict == .allow {
                    letThrough(captured.id, socket, isDecided: answer.isDecided)
                } else {
                    bridge.report(flowID: captured.id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: clock.now())
                }
                return Self.newFlowVerdict(answer.verdict)
            }
        }
    }
    /// Runs on state. Names a new flow. An earlier one with the same identifier is over: its reports could not be told from this one's.
    private func name(_ socket: NEFilterSocketFlow) -> UUID {
        let (name, earlier) = names.add(socket.identifier) { pending.holds($0) || running[$0] != nil }
        if let earlier, running.removeValue(forKey: earlier) != nil { connection.bridge?.cancel(flowID: earlier) }
        return name
    }
    /// Runs on state. Holds a new flow for the connected bridge with its backstop timer, or says why it cannot be held.
    private func admit(_ socket: NEFilterSocketFlow, _ captured: CapturedFlow) -> Admission {
        guard connection.isRunning else { return .refused(.providerStopped) }
        guard let bridge = connection.bridge else { return .refused(.noBridge) }
        if let situation = pending.refusal(for: captured.id) { return .refused(situation) }
        let expiry = ClockTimer(after: FlowDecisionTable<NEFilterSocketFlow>.backstop(for: captured.transport), clock: clock, queue: state) {
            [weak self] in
            guard let self, self.connection.isRunning, self.pending.holds(captured.id) else { return }
            self.finish(captured.id, .undecided(self.failMode.verdict(for: .silentService)), cancelRequest: true)
        }
        pending.hold(captured.id, flow: socket, timeout: expiry)
        return .held(bridge)
    }

    override func handle(_ report: NEFilterReport) {
        guard let flow = report.flow, report.event == .statistics || report.event == .flowClosed else { return }
        let identifier = flow.identifier
        if report.event == .flowClosed { state.async { self.closed(self.names.name(of: identifier)) } }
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
            guard self.connection.isRunning else { return }
            self.connection.bridge?.report(
                flowID: self.names.name(of: identifier), disposition: disposition, sent: sent, received: received, closed: closed, observedAt: observedAt)
        }
    }

    /// Runs on state. A flow that closes while it waits for its answer needs none: kept, it would be let through later and stay open for ever.
    private func closed(_ id: UUID) {
        running[id] = nil
        guard connection.isRunning, let held = pending.close(id) else { return }
        connection.bridge?.cancel(flowID: id)
        resumeFlow(held, with: Self.unreportedVerdict(.deny))
    }

    /// Runs exclusively on state. Late and duplicate service responses have no effect.
    private func finish(_ id: UUID, _ answer: FlowAnswer, cancelRequest: Bool) {
        guard connection.isRunning, pending.holds(id) else { return }
        if cancelRequest { connection.bridge?.cancel(flowID: id) }
        // Nil while `handleNewFlow` has not returned yet: it returns the first verdict itself.
        guard let flow = pending.answer(id, with: answer) else { return }
        let verdict = answer.verdict
        resumeFlow(flow, with: Self.newFlowVerdict(verdict))
        if verdict == .allow { letThrough(id, flow, isDecided: answer.isDecided) }
        // A flow dropped before its first byte gets no statistics or close report from the OS, so the history would never
        // see it. Report the denial here as a closed flow with no traffic.
        if verdict == .deny { connection.bridge?.report(flowID: id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: clock.now()) }
    }
    /// Runs on state. Drops running flows the policy forbids now.
    private func end(_ ids: [UUID]) {
        guard connection.isRunning else { return }
        for id in ids {
            pending.revoke(id)
            guard let open = running.removeValue(forKey: id) else { continue }
            update(open.flow, using: .drop(), for: .any)
        }
    }
    /// Runs on state. Remembers an open flow. One without a decision is asked about at once when a bridge is there, else when one connects;
    /// so a full table or a service that is not up yet lets a flow run only until the service is asked.
    private func letThrough(_ id: UUID, _ flow: NEFilterSocketFlow, isDecided: Bool) {
        guard running.count < Self.maximumRunning else { return }
        running[id] = Running(flow: flow, isDecided: isDecided)
        if !isDecided { readmit(id) }
    }
    private static let maximumRunning = 10_000
    private func readmit(_ id: UUID) {
        guard let open = running[id], let bridge = connection.bridge else { return }
        bridge.readmit(CapturedFlow(open.flow, id: id, observedAt: clock.now()), as: open.isDecided ? .allowed : .undecided) {
            [weak self, weak bridge] answer in
            guard let self else { return }
            self.state.async {
                guard self.running[id] != nil else {
                    bridge?.cancel(flowID: id)  // closed meanwhile
                    return
                }
                if answer.verdict == .deny {
                    self.end([id])
                    bridge?.report(flowID: id, disposition: .deny, sent: 0, received: 0, closed: true, observedAt: self.clock.now())
                } else if answer.isDecided {
                    self.running[id]?.isDecided = true
                } else if let bridge {
                    self.readmitLater(id, with: bridge)
                }
            }
        }
    }
    /// Runs on state. Asks again about a flow the service gave no answer for. A slow service may still be busy with the first question, whose
    /// late deny nobody waits for any more, and refuses the second until then; without another one the flow would run on unjudged.
    private func readmitLater(_ id: UUID, with asked: any DecisionBridge) {
        guard let vain = running[id]?.vainQuestions, vain < Self.maximumVainQuestions else { return }
        running[id]?.vainQuestions = vain + 1
        _ = ClockTimer(after: Self.firstRepeat * pow(2, Double(vain)), clock: clock, queue: state) { [weak self, weak asked] in
            // A new bridge asks about every open flow itself.
            guard let self, let asked, self.connection.bridge === asked, self.running[id] != nil else { return }
            self.readmit(id)
        }
    }
    /// After 5, 10, 20, 40 and 80 seconds.
    private static let firstRepeat: TimeInterval = 5
    private static let maximumVainQuestions = 5
    /// The verdict for a flow the service never saw: no statistics are asked for, because there is no admission to report against.
    private static func unreportedVerdict(_ verdict: BridgeVerdict) -> NEFilterNewFlowVerdict { verdict == .allow ? .allow() : .drop() }
    private static func newFlowVerdict(_ verdict: BridgeVerdict) -> NEFilterNewFlowVerdict {
        let result: NEFilterNewFlowVerdict = verdict == .allow ? .allow() : .drop()
        result.shouldReport = true
        result.statisticsReportFrequency = .low
        return result
    }
}
