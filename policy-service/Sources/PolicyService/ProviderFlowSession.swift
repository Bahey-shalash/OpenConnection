import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

/// The filter's side of one provider connection (SRP-SVC-05): flow admission, poll, retire, the reports that feed the statistics
/// and the connection history, and the filter's availability reports. Every call runs through the connection's operation gate,
/// which it shares with the DNS handler, so closing the connection drains both before the flows are retired and their rows closed.
actor ProviderFlowSession {
    /// The last accepted report of a flow: the verdict every later report must keep, and the observation the next one follows.
    struct ReportedFlow: Sendable {
        let disposition: Action
        let latest: TrafficObservation
    }

    let admission: any FlowAdmission
    let flowResolver: TrustedFlowResolver
    let dns: DNSAttributionService?
    let traffic: TrafficStatsHub?
    let bootID: String?
    let verifier: FilterVerifier?
    let failMode: (@Sendable () async -> FilterFailMode)?
    let protection: (@Sendable () async -> FilterProtection)?
    let damagedStateDefault: (@Sendable () async -> FilterDamagedDefault?)?
    let gate: ListenerOperationGate
    /// Where the DNS handler's open call waits; closing the connection ends it.
    let dnsNews: ChangeSignal?
    /// This connection generation: the lease every admitted flow is bound to.
    let owner = UUID()
    private var resolvedFlows: [String: ResolvedFlow] = [:]
    /// Per admitted flow: the time the filter observed it (a measurement for reports and history) and the service's own time of the
    /// first admission, which is the flow's `timestamp` for rule lifetimes (BUG-SVC-03). Set before the first suspension point, so a
    /// repeated or concurrent admission of the same flow presents the same timestamp.
    private var admissionTimes: [String: (observed: Date, trusted: Date)] = [:]
    /// Per reported flow, its last accepted report: the order and the byte deltas of the next one are checked against it.
    private var reported: [String: ReportedFlow] = [:]
    private var admitted = Set<String>()
    /// The allowed flows that never reported, with the order in which they were allowed. macOS reports nothing about one that closed while it
    /// waited, so at `maximumFlows` the oldest of them makes room. One that an earlier connection allowed may have reported to that one and
    /// is not among them.
    private var silent: [String: UInt64] = [:]
    private var allowedCount: UInt64 = 0
    private let maximumFlows: Int
    /// Flows whose traffic an earlier connection of the filter counted, until their first report here, which only sets where counting goes on.
    private var countedBefore = Set<String>()
    /// The one close in progress or done; later closers wait for it.
    private var closing: Task<Void, Never>?

    /// - Parameter failMode: the `filterFailMode` setting the filter fetches with `filterAvailability`; nil means `allow`.
    /// - Parameter protection: the protection the filter keeps while the service is away; nil sends none (the filter keeps what it saved).
    init(
        admission: any FlowAdmission, flowResolver: TrustedFlowResolver, dns: DNSAttributionService? = nil,
        traffic: TrafficStatsHub? = nil, bootID: String? = nil, verifier: FilterVerifier? = nil,
        failMode: (@Sendable () async -> FilterFailMode)? = nil, protection: (@Sendable () async -> FilterProtection)? = nil,
        damagedStateDefault: (@Sendable () async -> FilterDamagedDefault?)? = nil, gate: ListenerOperationGate = ListenerOperationGate(),
        dnsNews: ChangeSignal? = nil, maximumFlows: Int = 10_000
    ) {
        self.maximumFlows = maximumFlows
        self.damagedStateDefault = damagedStateDefault
        self.admission = admission
        self.flowResolver = flowResolver
        self.dns = dns
        self.traffic = traffic
        self.bootID = bootID
        self.verifier = verifier
        self.failMode = failMode
        self.protection = protection
        self.gate = gate
        self.dnsNews = dnsNews
    }

    // MARK: admission

    func evaluate(_ envelope: ProviderFlowEnvelope) async throws -> ProviderEvaluation {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        let id = envelope.id.uuidString
        // Rule lifetimes are judged against the service's clock, never the filter's claim. The filter's time stays a measurement.
        let times = admissionTimes[id] ?? (observed: envelope.observedAt, trusted: admission.currentTime)
        guard times.observed == envelope.observedAt else { throw ServiceError.flowIdentityConflict }
        let firstAdmission = admissionTimes[id] == nil
        let dropped = firstAdmission ? try makeRoom() : nil
        admissionTimes[id] = times
        if let dropped { await admission.retireProvider(flowID: dropped, owner: owner) }
        var resolved: ResolvedFlow
        do {
            resolved = try flowResolver.resolve(
                AuditFlowInput(
                    id: id, sourceAppAuditToken: envelope.sourceAppAuditToken, sourceProcessAuditToken: envelope.sourceProcessAuditToken,
                    direction: envelope.direction, transport: envelope.transport, protocolNumber: envelope.protocolNumber,
                    remoteAddress: envelope.remoteAddress, remotePort: envelope.remotePort, localPort: envelope.localPort,
                    assertedHostname: envelope.assertedHostname, timestamp: times.trusted))
        } catch {
            if firstAdmission { admissionTimes.removeValue(forKey: id) }
            throw error
        }
        let assessment = await addServiceFacts(to: &resolved, envelope: envelope)
        let evaluation = try await decide(resolved, change: assessment?.change, running: envelope.running, firstAdmission: firstAdmission)
        if case .pending = evaluation, let guardian = admission.identityGuard { await guardian.capture(flowID: id) }
        admitted.insert(id)
        if firstAdmission, envelope.running == .allowed { countedBefore.insert(id) }
        resolvedFlows[id] = resolved
        if case .decided(let result) = evaluation, envelope.running != .allowed { noteDecision(result, of: id) }
        switch evaluation {
        case .pending:
            if firstAdmission { traffic?.programSeen(resolved.primaryEvidence, at: times.trusted) }
            return ProviderEvaluation(state: .pending, decision: nil)
        case .decided(let result):
            if firstAdmission, !result.hideFromMonitor { traffic?.programSeen(resolved.primaryEvidence, at: times.trusted) }
            return ProviderEvaluation(state: .decided, decision: result)
        }
    }
    /// Lets go of the oldest silent flow when there is no room for another one. Returns the flow to retire, whose place is free at once.
    private func makeRoom() throws -> String? {
        guard admissionTimes.count >= maximumFlows else { return nil }
        guard let oldest = silent.min(by: { $0.value < $1.value })?.key else { throw ServiceError.promptLimit }
        if let user = resolvedFlows[oldest]?.flow.userID { traffic?.closeFlows([oldest], userID: user) }
        forget(oldest)
        return oldest
    }
    private func noteDecision(_ decision: ServiceDecision, of id: String) {
        guard decision.action == .allow, admitted.contains(id), reported[id] == nil, silent[id] == nil else { return }
        allowedCount += 1
        silent[id] = allowedCount
    }
    /// The coordinator's verdict for a resolved flow. A refused admission of a flow this connection never admitted leaves nothing
    /// behind; when the connection closed in the meantime, the flow is retired again and the call fails with `stopped`.
    private func decide(_ resolved: ResolvedFlow, change: IdentityChange?, running: RunningFlow?, firstAdmission: Bool) async throws -> Evaluation {
        let id = resolved.flow.id
        let evaluation: Evaluation
        do {
            evaluation = try await admission.evaluateProvider(
                resolved.flow, principal: resolved.principal, owner: owner, identityChange: change, running: running)
        } catch {
            if !admitted.contains(id) {
                if firstAdmission { admissionTimes.removeValue(forKey: id) }
                await admission.identityGuard?.forget(flowID: id)
            }
            throw error
        }
        guard !gate.isClosed else {
            admissionTimes.removeValue(forKey: id)
            await admission.retireProvider(flowID: id, owner: owner)
            throw ServiceError.stopped
        }
        return evaluation
    }
    /// What the service adds to a resolved flow from its own sources, never from the provider: the DNS names the observing process
    /// looked up, the boot identity, and the identity guard's stored-requirement states. Returns the guard's assessment.
    private func addServiceFacts(to resolved: inout ResolvedFlow, envelope: ProviderFlowEnvelope) async -> ApplicationIdentityGuard.Assessment? {
        let id = envelope.id.uuidString
        // DNS-correlated names come from the service's own observations; the name macOS reports only selects among them.
        // A repeated admission reuses the first lookup so late DNS observations cannot change an admitted flow.
        if let previous = resolvedFlows[id] {
            resolved.flow.verifiedHostnames = previous.flow.verifiedHostnames
            resolved.flow.suspectedHostnames = previous.flow.suspectedHostnames
        } else if let dns {
            resolved.flow.verifiedHostnames = await dns.verifiedHostnames(
                forAddress: resolved.flow.remoteAddress, processInstanceID: resolved.flow.process.instanceID,
                helperInstanceID: resolved.flow.helper?.instanceID, userID: resolved.flow.userID, assertedName: resolved.flow.assertedHostname)
            if resolved.flow.verifiedHostnames == nil, resolved.flow.assertedHostname == nil, [.udp, .tcp].contains(resolved.flow.transport),
                resolved.flow.direction == .outgoing
            {
                let suspected = await dns.suspectedHostnames(
                    forAddress: resolved.flow.remoteAddress, processInstanceID: resolved.flow.process.instanceID,
                    helperInstanceID: resolved.flow.helper?.instanceID, transport: resolved.flow.transport)
                resolved.flow.suspectedHostnames = suspected.isEmpty ? nil : suspected
            }
        }
        // Token source for "until restart" rules; the service's own boot identity, never a provider claim.
        resolved.flow.bootID = bootID
        // Application change protection. The guard returns the same answer for a repeated admission of this flow.
        guard let guardian = admission.identityGuard else { return nil }
        // Each path goes with the token of the process it was read from. The envelope's tokens name the socket owner even when the responsible
        // app was put in front of it, and then a tool's signature would be stored and checked as the app's.
        let found = await guardian.assess(
            flowID: id, processToken: InstanceToken.data(resolved.primaryEvidence.subject.instanceID) ?? envelope.sourceAppAuditToken,
            processPath: resolved.flow.process.path, helperToken: resolved.helperEvidence.flatMap { InstanceToken.data($0.subject.instanceID) },
            helperPath: resolved.flow.helper?.path)
        resolved.flow.process.storedRequirement = found.process
        if resolved.flow.helper != nil { resolved.flow.helper?.storedRequirement = found.helper }
        return found
    }
    /// The decision of a flow that waits for an answer, held open until there is one. Like `flowsToEnd` it stays outside the operation gate:
    /// the close ends it itself.
    func poll(_ id: String) async throws -> ProviderEvaluation {
        guard !gate.isClosed else { throw ServiceError.stopped }
        guard admitted.contains(id) else { throw ServiceError.unauthorized }
        let result = try await admission.nextProviderDecision(for: id, owner: owner) { [gate] in !gate.isClosed }
        guard !gate.isClosed else { throw ServiceError.stopped }
        if let result { noteDecision(result, of: id) }
        return ProviderEvaluation(state: result == nil ? .pending : .decided, decision: result)
    }
    func retire(_ id: String) async -> Bool {
        guard gate.begin() else { return false }
        defer { gate.end() }
        guard admitted.contains(id) else { return false }
        // Nothing more is reported for a retired flow, so its row is closed now unless a report closed it.
        if reported[id]?.latest.closed != true, let user = resolvedFlows[id]?.flow.userID { traffic?.closeFlows([id], userID: user) }
        forget(id)
        await admission.retireProvider(flowID: id, owner: owner)
        return true
    }

    // MARK: reports

    /// Accepts a report of an admitted flow: the flow, then the filter verification, then the report's order against the last one.
    /// What it says is recorded through the statistics hub, which cannot fail a report (K31). A repeat of the last report is accepted
    /// and changes nothing.
    func report(_ report: ProviderReport) async throws {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        let id = report.flowID.uuidString
        let now = admission.currentTime
        guard admitted.contains(id), let resolved = resolvedFlows[id] else {
            verifier?.check(flowID: id, admitted: false, decided: nil, reported: report.disposition, at: now)
            Log.notice(.filter, "Provider report for an unknown flow refused")
            throw ServiceError.unauthorized
        }
        guard report.disposition != .ask else { throw ServiceError.unauthorized }
        let decision: ServiceDecision?
        do { decision = try await admission.providerDecision(for: id, owner: owner) } catch {
            // The coordinator let go of it (`forgetEnded`). The filter asks about it anew.
            forget(id)
            throw error
        }
        // Filter verification (setting): compare what the provider says it did with what the service decided.
        verifier?.check(flowID: id, admitted: true, decided: decision?.action, reported: report.disposition, at: now)
        // An allow report requires an actual allow decision; provider-side timeout/failure may deny.
        if report.disposition == .allow && decision?.action != .allow {
            Log.error(.filter, "Provider reported an allow without an allow decision")
            throw ServiceError.unauthorized
        }
        guard var delta = try Self.accept(report, after: reported[id]) else { return }
        if countedBefore.remove(id) != nil { delta = TrafficCounter(sent: 0, received: 0) }
        silent[id] = nil
        reported[id] = ReportedFlow(disposition: report.disposition, latest: report.observation)
        traffic?.recordReport(
            FlowReport(
                userID: resolved.flow.userID, flowID: id, bytesIn: delta.received, bytesOut: delta.sent, closed: report.observation.closed,
                disposition: report.disposition == .allow ? .allowed : .denied, sequence: report.observation.sequence,
                undecided: decision == nil ? resolved.flow : nil))
    }

    /// The bytes a report adds after the last accepted one, or nil for an exact repeat of it. Every report of a flow keeps the first
    /// one's verdict; a closed flow reports nothing more; the sequence goes forward and counters never go back. The time says nothing about the
    /// order: it goes back when the clock is set, and reports refused for that were lost bytes and rows that never closed.
    static func accept(_ report: ProviderReport, after previous: ReportedFlow?) throws -> TrafficCounter? {
        let new = report.observation
        guard let previous else { return new.cumulative }
        guard previous.disposition == report.disposition else { throw ServiceError.flowIdentityConflict }
        let last = previous.latest
        if new.sequence == last.sequence {
            guard new == last else { throw ServiceError.flowIdentityConflict }
            return nil
        }
        guard !last.closed, new.sequence > last.sequence, new.cumulative.sent >= last.cumulative.sent,
            new.cumulative.received >= last.cumulative.received
        else { throw ServiceError.unauthorized }
        return TrafficCounter(sent: new.cumulative.sent - last.cumulative.sent, received: new.cumulative.received - last.cumulative.received)
    }
    /// The filter's report of flows without a decision, kept with the filter verification status, and the fail mode in force. A host
    /// that wires no setting answers `allow`, the default.
    func filterAvailability(_ report: FilterAvailabilityReport) async throws -> FilterAvailabilityReply {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        // Protection that is off blocks nothing while the service is away either. The filter puts Block Everything, in `protection`, first.
        let isOn = await admission.currentControls().filterEnabled
        let mode = isOn ? await failMode?() ?? .allow : .allow
        let protection = await protection?()
        let damaged = await damagedStateDefault?()
        verifier?.recordAvailability(report, failMode: mode, at: admission.currentTime)
        return FilterAvailabilityReply(failMode: mode, protection: protection, damagedStateDefault: damaged)
    }

    // MARK: running connections

    /// The connections of this provider that must end, held open until there are any. It stays outside the operation gate, which waits for
    /// every admitted call: the close ends this one itself.
    func flowsToEnd() async throws -> FlowsToEndReply {
        let ending = await admission.flowsToEnd(owner: owner) { [gate] in !gate.isClosed }
        guard !gate.isClosed else { throw ServiceError.stopped }
        return FlowsToEndReply(flowIDs: ending.compactMap(UUID.init(uuidString:)))
    }

    // MARK: close

    /// Refuses new work, waits for every admitted call of this connection (flow and DNS) to end, then retires the flows it owns.
    /// Idempotent: a second close waits for the first.
    func close() async {
        if let closing { return await closing.value }
        gate.close()
        dnsNews?.end(owner)
        let task = Task { await self.retireAll() }
        closing = task
        await task.value
    }
    private func retireAll() async {
        await gate.closeAndWait()
        await admission.forgetCalls(owner: owner)
        let ids = admitted
        // The rows of the flows this connection admitted stay open until a report closes them, so close those it never did.
        var open: [UInt32: [String]] = [:]
        for id in ids.sorted() where reported[id]?.latest.closed != true {
            if let user = resolvedFlows[id]?.flow.userID { open[user, default: []].append(id) }
        }
        admitted.removeAll()
        silent.removeAll()
        resolvedFlows.removeAll()
        admissionTimes.removeAll()
        reported.removeAll()
        countedBefore.removeAll()
        for (user, flows) in open.sorted(by: { $0.key < $1.key }) { traffic?.closeFlows(flows, userID: user) }
        for id in ids { await admission.retireProvider(flowID: id, owner: owner) }
    }
    private func forget(_ id: String) {
        admitted.remove(id)
        silent[id] = nil
        resolvedFlows.removeValue(forKey: id)
        admissionTimes.removeValue(forKey: id)
        reported.removeValue(forKey: id)
        countedBefore.remove(id)
    }
}
