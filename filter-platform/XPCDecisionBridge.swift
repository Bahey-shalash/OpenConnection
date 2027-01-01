import Clocks
import Foundation
import Darwin
import NetworkExtension
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary

enum XPCBridgeError: Error { case invalidConfiguration, notReady, handshakeRejected, malformedReply, transportFailure, stopped }

/// Client for the separate provider-role endpoint. Never accepts a caller-supplied path/UID/trust claim.
/// Both sides must pin their peer's signing identity. queue owns every mutable field and callback.
final class XPCDecisionBridge: DecisionBridge {
    private enum Phase { case idle, starting, running, stopped }
    private enum Destination { case service(String), endpoint(NSXPCListenerEndpoint) }
    private struct Pending {
        let completion: @Sendable (FlowAnswer) -> Void
        let timeout: ClockTimer
        var poll: ClockTimer?
        /// The service accepted the flow and reported it pending (an alert is open), this one or the one before it went away. Only then may
        /// a timeout deny it.
        var questionWasOpen: Bool
    }
    /// The default mode's verdict when the policy service cannot decide (unreachable, failed, malformed reply, silent until the
    /// deadline): allow. The bridge itself asks its `FailModeState` per situation; this value is what fakes complete with to stand in
    /// for the bridge in the default mode.
    static let serviceUnavailableVerdict = FailMode.allowAlways.verdict(for: .silentService)
    private var failureHandler: (@Sendable (Set<UUID>) -> Void)?
    /// A failure of the started bridge that came before its handler was set; the handler gets it once set (BUG-PLAT-02).
    private var unreportedFailure: Set<UUID>?
    private var endHandler: (@Sendable ([UUID]) -> Void)?
    private var forgottenHandler: (@Sendable (UUID) -> Void)?
    private struct Active {
        let verdict: BridgeVerdict
        var sequence: UInt64 = 0
        var sent: UInt64 = 0
        var received: UInt64 = 0
        var inFlight = false
        var queued: ProviderReport?
        var closing = false
        /// The service took a report of it.
        var isAcknowledged = false
        /// The policy forbids it now and the adapter dropped it, so its last OS report may name either verdict.
        var isEnding = false
        var retirement: ClockTimer?
    }
    private var active: [UUID: Active] = [:]
    /// Flows that run already and that the service has to judge, oldest first. One is asked about at a time, so that new flows, which wait
    /// for their answer, come first in the service. `readmitting` is the one asked about.
    private var readmissions: [Readmission] = []
    private var readmitting: UUID?
    /// The service ordered the end of the flow asked about before its answer arrived here: the answer it gave was an allow it took back.
    private var readmittingMustEnd = false
    private struct Readmission {
        let flow: CapturedFlow
        let state: RunningFlow
        let completion: @Sendable (FlowAnswer) -> Void
    }
    private let maximumTrackedFlows = 10_000
    private let queue = DispatchQueue(label: "local.openconnection.provider-xpc-client")
    private let destination: Destination
    private let daemonPin: PeerCodePin
    private let handshakeDuration: TimeInterval
    private let pollInterval: TimeInterval
    private let udpDuration: TimeInterval
    private let tcpDuration: TimeInterval
    /// Time for the deadlines, the poll and retirement timers and the timestamps the bridge stamps on its own reports.
    private let clock: any WallClock
    private var phase = Phase.idle
    private var connection: NSXPCConnection?
    private var startup: (@Sendable (Error?) -> Void)?
    private var handshakeTimer: ClockTimer?
    private let answers: RecentAnswers
    /// So many answers the service has not confirmed yet (`tellAnswers`).
    private var untold = 0
    /// How long connections wait for that.
    static let tellingDuration: TimeInterval = 0.5
    private var pending: [UUID: Pending] = [:]
    private let maximumPending = 256
    private var unbuildableEnvelopes = 0
    /// The fail mode for every case this bridge ends without a decision; it learns the mode into it and reports its counts.
    private let failMode: FailModeState
    /// Least time between two `filterAvailability` requests. They are sent when the bridge starts running and then from `decide`,
    /// so a bridge with no flows asks nothing and no timer runs.
    private let availabilityInterval: TimeInterval
    /// The request in flight: its counts go back into `failMode` when it fails, and a new one waits for it (or for four intervals).
    private var availabilityRequest: (sentAt: TimeInterval, report: FilterAvailabilityReport)?
    private var availabilityAskedAt: TimeInterval?
    /// A request that waits until the interval since the last one is over.
    private var laterAvailability: ClockTimer?

    init(
        serviceName: String, daemonPin: PeerCodePin, handshakeDuration: TimeInterval = 5, pollInterval: TimeInterval = 0.25, udpDuration: TimeInterval = 7,
        tcpDuration: TimeInterval = 29, clock: any WallClock = SystemClock(), failMode: FailModeState = FailModeState(), availabilityInterval: TimeInterval = 5,
        answers: RecentAnswers = RecentAnswers()
    ) throws {
        guard !serviceName.isEmpty,
            serviceName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) })
        else { throw XPCBridgeError.invalidConfiguration }
        self.destination = .service(serviceName)
        self.daemonPin = daemonPin
        self.handshakeDuration = handshakeDuration
        self.pollInterval = pollInterval
        self.udpDuration = udpDuration
        self.tcpDuration = tcpDuration
        self.clock = clock
        self.failMode = failMode
        self.availabilityInterval = availabilityInterval
        self.answers = answers
        try validateDurations()
    }
    /// Anonymous endpoints support a real local transport test without launchd installation.
    init(
        endpoint: NSXPCListenerEndpoint, daemonPin: PeerCodePin, handshakeDuration: TimeInterval = 5, pollInterval: TimeInterval = 0.25,
        udpDuration: TimeInterval = 7, tcpDuration: TimeInterval = 29, clock: any WallClock = SystemClock(), failMode: FailModeState = FailModeState(),
        availabilityInterval: TimeInterval = 5, answers: RecentAnswers = RecentAnswers()
    ) throws {
        self.destination = .endpoint(endpoint)
        self.daemonPin = daemonPin
        self.handshakeDuration = handshakeDuration
        self.pollInterval = pollInterval
        self.udpDuration = udpDuration
        self.tcpDuration = tcpDuration
        self.clock = clock
        self.failMode = failMode
        self.availabilityInterval = availabilityInterval
        self.answers = answers
        try validateDurations()
    }
    private func validateDurations() throws {
        guard [handshakeDuration, pollInterval, udpDuration, tcpDuration, availabilityInterval].allSatisfy({ $0.isFinite && $0 > 0 }), udpDuration < 8,
            tcpDuration < 30
        else {
            throw XPCBridgeError.invalidConfiguration
        }
    }

    func start(completion: @escaping @Sendable (Error?) -> Void) {
        queue.async { [self] in
            guard self.phase == .idle else {
                completion(XPCBridgeError.notReady)
                return
            }
            self.phase = .starting
            self.startup = completion
            let connection: NSXPCConnection
            switch self.destination {
            case .service(let service): connection = NSXPCConnection(machServiceName: service, options: .privileged)
            case .endpoint(let endpoint): connection = NSXPCConnection(listenerEndpoint: endpoint)
            }
            connection.setCodeSigningRequirement(self.daemonPin.requirement)
            connection.remoteObjectInterface = NSXPCInterface(with: ProviderRPC.self)
            connection.invalidationHandler = { [weak self] in self?.queue.async { [weak self] in self?.fail(XPCBridgeError.transportFailure) } }
            connection.interruptionHandler = { [weak self] in self?.queue.async { [weak self] in self?.fail(XPCBridgeError.transportFailure) } }
            self.connection = connection
            connection.resume()
            self.handshakeTimer = ClockTimer(after: self.handshakeDuration, clock: self.clock, queue: self.queue) { [weak self] in
                self?.fail(XPCBridgeError.notReady)
            }
            self.proxy()?.ready { [weak self] accepted in
                self?.queue.async { [weak self] in self?.receiveReady(accepted) }
            }
        }
    }
    private func receiveReady(_ accepted: Bool) {
        guard phase == .starting else { return }
        guard accepted else {
            fail(XPCBridgeError.handshakeRejected)
            return
        }
        answers.setTeller { [weak self] payload in self?.queue.async { [weak self] in self?.tell(payload) } }
        tellAnswers()
    }
    /// The service may just have started: it learns the names of the last lookups before it is asked about a connection. Those that take longer
    /// than `tellingDuration` arrive while connections are asked about already.
    private func tellAnswers() {
        let payloads = answers.all(at: clock.elapsed()).compactMap { try? WireCoding.encoder.encode($0) }
        guard !payloads.isEmpty else { return run() }
        untold = payloads.count
        handshakeTimer?.cancel()
        handshakeTimer = ClockTimer(after: Self.tellingDuration, clock: clock, queue: queue) { [weak self] in self?.run() }
        for payload in payloads {
            proxy()?.observeDNS(payload: payload) { [weak self] _ in
                self?.queue.async { [weak self] in
                    guard let self else { return }
                    self.untold -= 1
                    if self.untold == 0 { self.run() }
                }
            }
        }
    }
    private func tell(_ payload: Data) {
        guard phase != .stopped else { return }
        proxy()?.observeDNS(payload: payload) { _ in }
    }
    private func run() {
        guard phase == .starting else { return }
        handshakeTimer?.cancel()
        handshakeTimer = nil
        phase = .running
        let callback = startup
        startup = nil
        callback?(nil)
        askForAvailability()
        askForFlowsToEnd()
    }

    /// Runs synchronously on the bridge queue, so the cases decided at once (table full, no envelope) complete before `decide` returns
    /// and the provider returns their verdict from `handleNewFlow` itself (BUG-PLAT-05). Never call it from a completion or failure
    /// handler, which run on that queue.
    func decide(_ flow: CapturedFlow, after wait: EarlierWait, completion: @escaping @Sendable (FlowAnswer) -> Void) {
        queue.sync { [self] in
            guard self.phase == .running else { return }
            self.askForAvailability()
            if let situation = self.refusal(flow) {
                completion(.undecided(self.failMode.verdict(for: situation)))
                return
            }
            guard let envelope = Self.envelope(flow) else {
                self.countUnbuildableEnvelope(flow, verdict: self.failMode.verdict(for: .noEnvelope), completion: completion)
                return
            }
            guard let payload = try? WireCoding.encoder.encode(envelope), payload.count <= 65_536 else {
                completion(.undecided(self.failMode.verdict(for: .encodeFailed)))
                return
            }
            let duration = flow.transport == .tcp ? self.tcpDuration : self.udpDuration
            // Hardly late: the provider's backstop comes one second later, and it lets through what is not decided by then.
            let timeout = ClockTimer(after: max(0, duration - wait.duration), tolerance: 0.1, clock: self.clock, queue: self.queue) { [weak self] in
                self?.timedOut(flow.id)
            }
            self.pending[flow.id] = Pending(completion: completion, timeout: timeout, questionWasOpen: wait.questionWasOpen)
            self.proxy()?.evaluate(payload: payload) { [weak self] data, error in
                self?.queue.async { [weak self] in self?.receive(data, error: error, id: flow.id) }
            }
        }
    }

    func readmit(_ flow: CapturedFlow, as state: RunningFlow, completion: @escaping @Sendable (FlowAnswer) -> Void) {
        queue.async {
            self.readmissions.append(Readmission(flow: flow, state: state, completion: completion))
            self.readmitNext()
        }
    }
    /// Runs on the bridge queue. A flow that cannot be asked about stays as it is.
    private func readmitNext() {
        while phase == .running, readmitting == nil, !readmissions.isEmpty {
            let next = readmissions.removeFirst()
            let id = next.flow.id
            guard pending[id] == nil, active[id] == nil, pending.count + active.count < maximumTrackedFlows,
                let envelope = Self.envelope(next.flow, running: next.state), let payload = try? WireCoding.encoder.encode(envelope), payload.count <= 65_536
            else {
                next.completion(.undecided(.allow))
                continue
            }
            readmitting = id
            proxy()?.evaluate(payload: payload) { [weak self] data, _ in
                self?.queue.async { [weak self] in self?.receive(data, for: next) }
            }
        }
    }
    private func receive(_ data: Data?, for readmission: Readmission) {
        let id = readmission.flow.id
        guard phase == .running, readmitting == id else { return }
        readmitting = nil
        let mustEnd = readmittingMustEnd
        readmittingMustEnd = false
        if let data, data.count <= 65_536, case .decided(let verdict) = try? Self.interpret(data, flowID: id) {
            active[id] = Active(verdict: verdict)
            if mustEnd { markEnding(id) }
            readmission.completion(FlowAnswer(verdict: mustEnd ? .deny : verdict))
        } else {
            retire(id)
            readmission.completion(.undecided(.allow))
        }
        readmitNext()
    }

    /// Why this running bridge cannot take the flow to the service, or nil when it can. Runs on the bridge queue.
    private func refusal(_ flow: CapturedFlow) -> NoDecision? {
        guard pending[flow.id] == nil, active[flow.id] == nil else { return .duplicateFlow }
        guard pending.count < maximumPending else { return .pendingFull }
        guard pending.count + active.count < maximumTrackedFlows else { return .trackedFull }
        return nil
    }

    /// Flows ended without a decision because no envelope could be built for them (K09): counted, and logged at the 1st, 2nd, 4th,
    /// 8th, ... so a shape macOS reports that the envelope does not accept shows up in the log without flooding it.
    private func countUnbuildableEnvelope(_ flow: CapturedFlow, verdict: BridgeVerdict, completion: @Sendable (FlowAnswer) -> Void) {
        unbuildableEnvelopes += 1
        if unbuildableEnvelopes & (unbuildableEnvelopes - 1) == 0 {
            Log.error(
                .filter,
                "flow \(verdict == .allow ? "allowed" : "denied") without a policy decision: no envelope could be built (\(unbuildableEnvelopes) so far; "
                    + "family \(flow.socketFamily), \(flow.transport.rawValue), type \(flow.socketType), protocol \(flow.socketProtocol), "
                    + "\(flow.direction.rawValue))",
                detail: flow.remote.map { "remote \($0.host)" })
        }
        completion(.undecided(verdict))
    }

    /// `ProviderRPC.filterAvailability`: reports the flows without a decision and learns the fail mode. Sent when the bridge starts
    /// running and then at most every `availabilityInterval`, from `decide`; a request still in flight blocks the next for four intervals.
    /// A failed request keeps the mode the filter has and puts its counts back. Runs on the bridge queue.
    private func askForAvailability() {
        guard phase == .running else { return }
        let now = clock.uptime()
        if let asked = availabilityAskedAt, now - asked < (availabilityRequest == nil ? availabilityInterval : availabilityInterval * 4) { return }
        if let lost = availabilityRequest { failMode.restore(lost.report) }
        let report = failMode.takeReport()
        guard let payload = try? WireCoding.encoder.encode(report) else {
            failMode.restore(report)
            return
        }
        availabilityAskedAt = now
        availabilityRequest = (now, report)
        proxy()?.filterAvailability(payload: payload) { [weak self] data, error in
            self?.queue.async { [weak self] in self?.receiveAvailability(data, error: error, sentAt: now) }
        }
    }
    /// The same now, or as soon as the interval since the last request allows: a change must not wait for the next connection.
    private func askForAvailabilitySoon() {
        let wait = (availabilityAskedAt ?? -.infinity) + availabilityInterval - clock.uptime()
        guard wait > 0 else { return askForAvailability() }
        guard laterAvailability == nil else { return }
        laterAvailability = ClockTimer(after: wait, clock: clock, queue: queue) { [weak self] in
            self?.laterAvailability = nil
            self?.askForAvailability()
        }
    }
    private func receiveAvailability(_ data: Data?, error: String?, sentAt: TimeInterval) {
        guard let request = availabilityRequest, request.sentAt == sentAt else { return }
        availabilityRequest = nil
        guard error == nil, let data, data.count <= 65_536, let reply = try? WireCoding.decoder.decode(FilterAvailabilityReply.self, from: data) else {
            failMode.restore(request.report)
            return
        }
        failMode.learn(reply.failMode, protection: reply.protection, damagedDefault: reply.damagedStateDefault)
    }
    func setEndHandler(_ handler: @escaping @Sendable ([UUID]) -> Void) { queue.async { self.endHandler = handler } }
    func setForgottenHandler(_ handler: @escaping @Sendable (UUID) -> Void) { queue.async { self.forgottenHandler = handler } }
    /// `ProviderRPC.flowsToEnd`: leaves one call open with the service, which answers it when running flows must end. Runs on the bridge queue.
    private func askForFlowsToEnd() {
        guard phase == .running else { return }
        proxy()?.flowsToEnd { [weak self] data, _ in
            self?.queue.async { [weak self] in self?.receiveFlowsToEnd(data) }
        }
    }
    private func receiveFlowsToEnd(_ data: Data?) {
        guard phase == .running else { return }
        // An answer means that the rules or switches changed, and with them maybe what holds while the service is away.
        askForAvailabilitySoon()
        guard let data, data.count <= 65_536, let reply = try? WireCoding.decoder.decode(FlowsToEndReply.self, from: data) else {
            // The call failed: ask again later rather than in a loop.
            _ = ClockTimer(after: availabilityInterval, clock: clock, queue: queue) { [weak self] in self?.askForFlowsToEnd() }
            return
        }
        // The service allowed a flow and forbade it before its first answer arrived here.
        for id in reply.flowIDs where pending[id] != nil { finish(id, .deny) }
        if let readmitting, reply.flowIDs.contains(readmitting) { readmittingMustEnd = true }
        let running = reply.flowIDs.filter { active[$0]?.verdict == .allow }
        for id in running { markEnding(id) }
        if !running.isEmpty { endHandler?(running) }
        askForFlowsToEnd()
    }
    private func markEnding(_ id: UUID) {
        active[id]?.isEnding = true
        // The OS reports the close with the last byte counts; without that report the flow is retired here.
        if active[id]?.closing == false { active[id]?.retirement = retirement(of: id) }
    }
    /// Retires a flow whose last report is not acknowledged, or never comes, within two seconds.
    private func retirement(of id: UUID) -> ClockTimer {
        ClockTimer(after: 2, clock: clock, queue: queue) { [weak self] in
            guard let self, self.active.removeValue(forKey: id) != nil else { return }
            self.retire(id)
        }
    }
    /// How many flows wait for a person's answer: the service reported their question as open.
    var openQuestionCount: Int { queue.sync { pending.values.count { $0.questionWasOpen } } }
    /// Number of flows ended so far without a decision because no envelope could be built for them.
    var unbuildableEnvelopeCount: Int { queue.sync { unbuildableEnvelopes } }

    func cancel(flowID: UUID) {
        queue.async { [self] in
            if let record = self.pending.removeValue(forKey: flowID) {
                record.timeout.cancel()
                record.poll?.cancel()
            }
            self.active.removeValue(forKey: flowID)?.retirement?.cancel()
            self.retire(flowID)
            // A late evaluate reply repeats retirement after the daemon's admission has completed.
        }
    }
    func stop() { queue.async { self.fail(XPCBridgeError.stopped) } }

    private func proxy() -> (any ProviderRPC)? {
        guard let connection else {
            fail(XPCBridgeError.notReady)
            return nil
        }
        guard
            let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
                self?.queue.async { [weak self] in self?.fail(XPCBridgeError.transportFailure) }
            }) as? ProviderRPC
        else {
            fail(XPCBridgeError.transportFailure)
            return nil
        }
        return proxy
    }
    private func receive(_ data: Data?, error: String?, id: UUID) {
        guard phase == .running else { return }
        guard pending[id] != nil else {
            if active[id] == nil { retire(id) }
            return
        }
        guard error == nil else {
            finish(id, .undecided(failMode.verdict(for: .admissionRejected)))
            return
        }
        guard let data, data.count <= 65_536, let reply = try? Self.interpret(data, flowID: id) else {
            finish(id, .undecided(failMode.verdict(for: .malformedReply)))
            return
        }
        switch reply {
        case .decided(let verdict): finish(id, FlowAnswer(verdict: verdict), keepForReports: true)
        case .pending:
            pending[id]?.questionWasOpen = true
            askForDecision(id)
        }
    }
    /// `ProviderRPC.poll`: leaves a call open that the service answers once the flow is decided. Runs on the bridge queue.
    private func askForDecision(_ id: UUID) {
        guard phase == .running, pending[id] != nil else { return }
        proxy()?.poll(flowID: id.uuidString) { [weak self] data, error in
            self?.queue.async { [weak self] in self?.receiveDecision(data, error: error, id: id) }
        }
    }
    private func receiveDecision(_ data: Data?, error: String?, id: UUID) {
        // Nobody waits any more: the flow was cancelled or timed out, and retired then.
        guard phase == .running, pending[id] != nil else { return }
        guard error == nil, let data, data.count <= 65_536, case .pending = try? Self.interpret(data, flowID: id) else {
            return receive(data, error: error, id: id)
        }
        // An older service answers at once, decided or not.
        pending[id]?.poll = ClockTimer(after: pollInterval, clock: clock, queue: queue) { [weak self] in self?.askForDecision(id) }
    }
    /// An alert the service reported as open and that nobody answered is denied, as in the vendor; a flow the service
    /// never answered is a silent service and gets the fail mode's verdict.
    private func timedOut(_ id: UUID) {
        guard let record = pending[id] else { return }
        guard record.questionWasOpen else {
            finish(id, .undecided(failMode.verdict(for: .silentService)))
            return
        }
        // Record the denial in the connection history as a closed, empty flow; the acknowledgement retires the alert at once.
        finish(id, .deny, keepForReports: true)
        guard var denied = active[id] else { return }
        let now = clock.now()
        denied.sequence = 1
        denied.closing = true
        denied.inFlight = true
        active[id] = denied
        sendReport(
            ProviderReport(flowID: id, disposition: .deny, observation: TrafficObservation(sequence: 1, observedAt: now, sent: 0, received: 0, closed: true)))
    }
    func setFailureHandler(_ handler: @escaping @Sendable (Set<UUID>) -> Void) {
        queue.async {
            if let openQuestions = self.unreportedFailure {
                self.unreportedFailure = nil
                handler(openQuestions)
            } else if self.phase != .stopped {
                self.failureHandler = handler
            }
        }
    }
    private func finish(_ id: UUID, _ answer: FlowAnswer, keepForReports: Bool = false) {
        guard let record = pending.removeValue(forKey: id) else { return }
        record.timeout.cancel()
        record.poll?.cancel()
        if keepForReports { active[id] = Active(verdict: answer.verdict) } else { retire(id) }
        record.completion(answer)
    }
    func report(flowID: UUID, disposition: BridgeVerdict, sent: UInt64, received: UInt64, closed: Bool, observedAt: Date) {
        queue.async { [self] in
            guard phase == .running, var record = active[flowID], !record.closing,
                record.verdict == disposition || record.isEnding, record.sequence < UInt64.max,
                sent >= record.sent, received >= record.received
            else { return }
            record.sequence += 1
            record.sent = sent
            record.received = received
            let observation = TrafficObservation(sequence: record.sequence, observedAt: observedAt, sent: sent, received: received, closed: closed)
            let message = ProviderReport(flowID: flowID, disposition: record.verdict == .allow ? .allow : .deny, observation: observation)
            record.closing = closed
            if closed {
                record.retirement?.cancel()
                record.retirement = retirement(of: flowID)
            }
            if record.inFlight {
                record.queued = message
                active[flowID] = record
            } else {
                record.inFlight = true
                active[flowID] = record
                sendReport(message)
            }
        }
    }
    private func sendReport(_ report: ProviderReport) {
        guard let data = try? WireCoding.encoder.encode(report), data.count <= 65_536 else {
            active.removeValue(forKey: report.flowID)?.retirement?.cancel()
            retire(report.flowID)
            return
        }
        proxy()?.report(payload: data) { [weak self] accepted in
            self?.queue.async { [self] in
                guard let self, var record = self.active[report.flowID] else { return }
                if accepted { record.isAcknowledged = true }
                if report.observation.closed {
                    record.retirement?.cancel()
                    self.active.removeValue(forKey: report.flowID)
                    self.retire(report.flowID)
                } else if !accepted, !record.isAcknowledged, !record.closing, !record.isEnding, record.verdict == .allow {
                    self.active.removeValue(forKey: report.flowID)
                    self.forgottenHandler?(report.flowID)
                } else if let queued = record.queued {
                    record.queued = nil
                    self.active[report.flowID] = record
                    self.sendReport(queued)
                } else {
                    record.inFlight = false
                    self.active[report.flowID] = record
                }
                // A false acknowledgement means unavailable/rejected history, not stored statistics.
                // Policy decisions remain enforced; this transport does not fabricate a history entry.
            }
        }
    }

    private func retire(_ id: UUID) {
        guard phase == .running else { return }
        proxy()?.retire(flowID: id.uuidString) { _ in }
    }
    /// Ends this bridge. It answers no flow that still waits: the provider holds them and asks the next bridge.
    private func fail(_ error: Error) {
        guard phase != .stopped else { return }
        let openQuestions = Set(pending.filter { $0.value.questionWasOpen }.keys)
        for record in active.values { record.retirement?.cancel() }
        active.removeAll()
        readmissions.removeAll()
        for record in pending.values {
            record.timeout.cancel()
            record.poll?.cancel()
        }
        pending.removeAll()
        handshakeTimer?.cancel()
        handshakeTimer = nil
        phase = .stopped
        let initial = startup
        startup = nil
        let old = connection
        connection = nil
        old?.invalidate()
        if let lost = availabilityRequest {
            availabilityRequest = nil
            failMode.restore(lost.report)
        }
        endHandler = nil
        forgottenHandler = nil
        initial?(error)
        // A running bridge that loses its service tells the provider, which drops it and reconnects later.
        // One that fails before the provider set its handler reports when the handler is set, or it is never reconnected.
        if initial == nil {
            if let handler = failureHandler {
                failureHandler = nil
                handler(openQuestions)
            } else {
                unreportedFailure = openQuestions
            }
        }
        // Connection invalidation closes the daemon's per-connection flow owner, including
        // evaluate requests that were still awaiting admission when stop/cancel raced them.
    }

    enum Reply { case pending, decided(BridgeVerdict) }
    static func interpret(_ data: Data, flowID: UUID) throws -> Reply {
        let result = try WireCoding.decoder.decode(ProviderEvaluation.self, from: data)
        switch result.state {
        case .pending:
            guard result.decision == nil else { throw XPCBridgeError.malformedReply }
            return .pending
        case .decided:
            guard let decision = result.decision, decision.flowID == flowID.uuidString else { throw XPCBridgeError.malformedReply }
            switch decision.action {
            case .allow: return .decided(.allow)
            case .deny: return .decided(.deny)
            case .ask: throw XPCBridgeError.malformedReply
            }
        }
    }
    static func envelope(_ flow: CapturedFlow, running: RunningFlow? = nil) -> ProviderFlowEnvelope? {
        guard let app = flow.sourceAppAuditToken, let process = flow.sourceProcessAuditToken,
            app.count == AuditProcessIdentity.auditTokenByteCount, process.count == AuditProcessIdentity.auditTokenByteCount,
            let remote = flow.remote, let address = canonicalAddress(remote.host), address.family == flow.socketFamily
        else { return nil }
        let direction: PolicyCore.Direction
        switch flow.direction {
        case .incoming: direction = .incoming
        case .outgoing: direction = .outgoing
        case .unknown: return nil
        }
        let transport: PolicyCore.Transport
        switch flow.transport {
        case .tcp:
            guard flow.socketProtocol == IPPROTO_TCP, flow.socketType == SOCK_STREAM else { return nil }
            transport = .tcp
        case .udp:
            guard flow.socketProtocol == IPPROTO_UDP, flow.socketType == SOCK_DGRAM else { return nil }
            transport = .udp
        // ICMP and other protocols go to the policy like TCP and UDP, so the operation mode and rules decide them. They used to be
        // refused here, which denied every ping even in Silent Allow. ICMP has no port; a port-restricted rule's ICMP handling is
        // spec row 26 (unresolved) and is the policy's call.
        case .icmp:
            guard flow.socketProtocol == IPPROTO_ICMP || flow.socketProtocol == IPPROTO_ICMPV6 else { return nil }
            transport = .icmp
        case .other: transport = .other
        }
        guard flow.socketFamily == AF_INET || flow.socketFamily == AF_INET6 else { return nil }
        let hasPorts = transport == .tcp || transport == .udp
        return ProviderFlowEnvelope(
            id: flow.id, sourceAppAuditToken: app, sourceProcessAuditToken: process,
            direction: direction, transport: transport,
            // 0 is a socket that named no protocol, which says nothing a rule could be about.
            protocolNumber: hasPorts || flow.socketProtocol == 0 ? nil : UInt8(exactly: flow.socketProtocol), remoteAddress: address.text,
            remotePort: hasPorts ? remote.port : nil,
            localPort: hasPorts && direction == .incoming ? flow.local?.port : nil,
            assertedHostname: hostname(flow.assertedHostname), observedAt: flow.observedAt, running: running)
    }
    /// The program chooses this name. One that no host can have says nothing, and must not keep the flow from being judged.
    private static func hostname(_ name: String?) -> String? {
        name.flatMap { !$0.isEmpty && $0.utf8.count <= HostnameNormalizer.maximumNameBytes + ($0.hasSuffix(".") ? 1 : 0) ? $0 : nil }
    }
    /// The family of a numeric remote host and the text the policy matches (BUG-PLAT-03). A link-local scope (`fe80::1%en0`) is
    /// dropped; an IPv4-mapped address (`::ffff:a.b.c.d`, an IPv4 peer of a dual-stack socket) keeps the IPv6 family of its socket
    /// but reaches the policy as IPv4, so IPv4 rules match it.
    private static func canonicalAddress(_ value: String) -> (family: Int32, text: String)? {
        let unscoped = String(value.prefix { $0 != "%" })
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if unscoped.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 { return (AF_INET, unscoped) }
        guard unscoped.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 else { return nil }
        let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
        guard bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff else { return (AF_INET6, unscoped) }
        return (AF_INET6, bytes[12...].map(String.init).joined(separator: "."))
    }
}

/// Extension target entry point. Signed bundle metadata supplies installed daemon identity;
/// absent/invalid metadata fails startup instead of using an unpinned local service.
@available(macOS 15.4, *)
@objc(OpenConnectionXPCFilterDataProvider)
final class XPCFilterDataProvider: FilterDataProvider {
    /// macOS makes the provider with this one.
    override init() { super.init(failMode: FailModeState(saved: .live)) }

    override func makeBridge() throws -> DecisionBridge {
        guard let service = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyServiceName") as? String,
            let team = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyTeamIdentifier") as? String,
            let identifier = Bundle.main.object(forInfoDictionaryKey: "OpenConnectionPolicyBundleIdentifier") as? String
        else { throw XPCBridgeError.invalidConfiguration }
        return try XPCDecisionBridge(
            serviceName: service, daemonPin: .developer(team: team, bundleIdentifier: identifier), clock: clock, failMode: failMode,
            answers: .shared)
    }
}
