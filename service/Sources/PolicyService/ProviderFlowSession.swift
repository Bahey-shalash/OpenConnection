import Foundation
import PolicyCore
import ConnectionHistory
import ProcessIdentityBoundary
import PolicyWire

/// The filter's side of one provider connection (SRP-SVC-05): flow admission, poll, retire, the reports that feed the history and
/// the traffic statistics, and the filter's availability reports. Every call runs through the connection's operation gate, which
/// it shares with the DNS handler, so closing the connection drains both before the flows are retired.
actor ProviderFlowSession {
    let admission: any FlowAdmission
    let history: ConnectionHistoryStore?
    let flowResolver: TrustedFlowResolver
    let dns: DNSAttributionService?
    let traffic: TrafficStatsHub?
    let bootID: String?
    let verifier: FilterVerifier?
    let failMode: (@Sendable () async -> FilterFailMode)?
    let gate: ListenerOperationGate
    /// This connection generation: the lease every admitted flow is bound to.
    let owner = UUID()
    /// Last accepted cumulative counters per flow, to turn reports into byte deltas for the traffic statistics.
    private var cumulative: [String: TrafficCounter] = [:]
    private var resolvedFlows: [String: ResolvedFlow] = [:]
    /// Per admitted flow: the time the filter observed it (a measurement for reports and history) and the service's own time of the
    /// first admission, which is the flow's `timestamp` for rule lifetimes (BUG-SVC-03). Set before the first suspension point, so a
    /// repeated or concurrent admission of the same flow presents the same timestamp.
    private var admissionTimes: [String: (observed: Date, trusted: Date)] = [:]
    private var reported: [String: ConnectionDescriptor] = [:]
    private var admitted = Set<String>()
    /// The one close in progress or done; later closers wait for it.
    private var closing: Task<Void, Never>?

    /// - Parameter failMode: the `filterFailMode` setting the filter fetches with `filterAvailability`; nil means `allow`.
    init(
        admission: any FlowAdmission, history: ConnectionHistoryStore?, flowResolver: TrustedFlowResolver, dns: DNSAttributionService? = nil,
        traffic: TrafficStatsHub? = nil, bootID: String? = nil, verifier: FilterVerifier? = nil,
        failMode: (@Sendable () async -> FilterFailMode)? = nil, gate: ListenerOperationGate = ListenerOperationGate()
    ) {
        self.admission = admission
        self.history = history
        self.flowResolver = flowResolver
        self.dns = dns
        self.traffic = traffic
        self.bootID = bootID
        self.verifier = verifier
        self.failMode = failMode
        self.gate = gate
    }

    // MARK: admission

    func evaluate(_ envelope: ProviderFlowEnvelope) async throws -> ProviderEvaluation {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        let id = envelope.id.uuidString
        guard admitted.contains(id) || admitted.count < 10_000 else { throw ServiceError.promptLimit }
        // Rule lifetimes are judged against the service's clock, never the filter's claim. The filter's time stays a measurement.
        let times = admissionTimes[id] ?? (observed: envelope.observedAt, trusted: admission.currentTime)
        guard times.observed == envelope.observedAt else { throw ServiceError.flowIdentityConflict }
        let firstAdmission = admissionTimes[id] == nil
        admissionTimes[id] = times
        var resolved: ResolvedFlow
        do {
            resolved = try flowResolver.resolve(
                AuditFlowInput(
                    id: id, sourceAppAuditToken: envelope.sourceAppAuditToken, sourceProcessAuditToken: envelope.sourceProcessAuditToken,
                    direction: envelope.direction, transport: envelope.transport, remoteAddress: envelope.remoteAddress,
                    remotePort: envelope.remotePort, assertedHostname: envelope.assertedHostname, timestamp: times.trusted))
        } catch {
            if firstAdmission { admissionTimes.removeValue(forKey: id) }
            throw error
        }
        let assessment = await addServiceFacts(to: &resolved, envelope: envelope)
        let evaluation = try await decide(resolved, change: assessment?.change, firstAdmission: firstAdmission)
        if case .pending = evaluation, let guardian = admission.identityGuard { await guardian.capture(flowID: id) }
        admitted.insert(id)
        resolvedFlows[id] = resolved
        switch evaluation {
        case .pending: return ProviderEvaluation(state: .pending, decision: nil)
        case .decided(let result): return ProviderEvaluation(state: .decided, decision: result)
        }
    }
    /// The coordinator's verdict for a resolved flow. A refused admission of a flow this connection never admitted leaves nothing
    /// behind; when the connection closed in the meantime, the flow is retired again and the call fails with `stopped`.
    private func decide(_ resolved: ResolvedFlow, change: IdentityChange?, firstAdmission: Bool) async throws -> Evaluation {
        let id = resolved.flow.id
        let evaluation: Evaluation
        do { evaluation = try await admission.evaluateProvider(resolved.flow, principal: resolved.principal, owner: owner, identityChange: change) } catch {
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
        // DNS-correlated names are looked up by the service from the observing process's own cache scope.
        // A repeated admission reuses the first lookup so late DNS observations cannot change an admitted flow.
        if let previous = resolvedFlows[id] {
            resolved.flow.verifiedHostnames = previous.flow.verifiedHostnames
        } else if let dns, let instance = resolved.flow.process.instanceID {
            resolved.flow.verifiedHostnames = await dns.verifiedHostnames(
                forAddress: resolved.flow.remoteAddress, processInstanceID: instance, userID: resolved.flow.userID)
        }
        // Token source for "until restart" rules; the service's own boot identity, never a provider claim.
        resolved.flow.bootID = bootID
        // Application change protection. The guard returns the same answer for a repeated admission of this flow.
        guard let guardian = admission.identityGuard else { return nil }
        let helperToken = envelope.sourceProcessAuditToken.flatMap { $0 == envelope.sourceAppAuditToken ? nil : $0 }
        let found = await guardian.assess(
            flowID: id, processToken: envelope.sourceAppAuditToken, processPath: resolved.flow.process.path, helperToken: helperToken,
            helperPath: resolved.flow.helper?.path)
        resolved.flow.process.storedRequirement = found.process
        if resolved.flow.helper != nil { resolved.flow.helper?.storedRequirement = found.helper }
        return found
    }
    func poll(_ id: String) async throws -> ProviderEvaluation {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        guard admitted.contains(id) else { throw ServiceError.unauthorized }
        let result = try await admission.providerDecision(for: id, owner: owner)
        guard !gate.isClosed else { throw ServiceError.stopped }
        return ProviderEvaluation(state: result == nil ? .pending : .decided, decision: result)
    }
    func retire(_ id: String) async -> Bool {
        guard gate.begin() else { return false }
        defer { gate.end() }
        guard admitted.remove(id) != nil else { return false }
        forget(id)
        await admission.retireProvider(flowID: id, owner: owner)
        return true
    }

    // MARK: reports

    func report(_ report: ProviderReport) async throws {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        let id = report.flowID.uuidString
        let now = admission.currentTime
        guard admitted.contains(id), let resolved = resolvedFlows[id], let observedAt = admissionTimes[id]?.observed else {
            verifier?.check(flowID: id, admitted: false, decided: nil, reported: report.disposition, at: now)
            Log.notice(.filter, "Provider report for an unknown flow refused")
            throw ServiceError.unauthorized
        }
        guard let history, report.disposition != .ask, report.observation.observedAt <= now, report.observation.observedAt >= observedAt else {
            throw ServiceError.unauthorized
        }
        let decision = try await admission.providerDecision(for: id, owner: owner)
        // Filter verification (setting): compare what the provider says it did with what the service decided.
        verifier?.check(flowID: id, admitted: true, decided: decision?.action, reported: report.disposition, at: now)
        // An allow report requires an actual allow decision; provider-side timeout/failure may deny.
        if report.disposition == .allow && decision?.action != .allow {
            Log.error(.filter, "Provider reported an allow without an allow decision")
            throw ServiceError.unauthorized
        }
        let descriptor = try descriptor(for: report, resolved: resolved, decision: decision, startedAt: observedAt)
        try await history.open(descriptor, now: now)
        reported[id] = descriptor
        try await history.observe(flowID: id, userID: resolved.flow.userID, report.observation, now: now)
        // Accepted by the history store, so counters did not regress. Feed the monitor statistics with the delta.
        recordTraffic(report, userID: resolved.flow.userID)
        if decision?.hideFromMonitor == true { try await history.hide(flowID: id, userID: resolved.flow.userID, now: now) }
    }
    /// The history entry of a reported flow: the first report's, and every later report must keep its verdict.
    private func descriptor(for report: ProviderReport, resolved: ResolvedFlow, decision: ServiceDecision?, startedAt: Date) throws
        -> ConnectionDescriptor
    {
        let id = report.flowID.uuidString
        let verdict: HistoricalVerdict = report.disposition == .allow ? .allowed : .denied
        if let previous = reported[id] {
            guard previous.historicalVerdict == verdict else { throw ServiceError.flowIdentityConflict }
            return previous
        }
        let flow = resolved.flow
        return ConnectionDescriptor(
            flowID: id, userID: flow.userID, processInstanceID: flow.process.instanceID ?? resolved.primaryEvidence.subject.instanceID,
            executablePath: flow.process.path, remoteAddress: flow.remoteAddress, remotePort: flow.remotePort,
            verifiedHostnames: flow.verifiedHostnames ?? [], assertedHostname: flow.assertedHostname,
            transport: HistoryTransport(rawValue: flow.transport.rawValue) ?? .other,
            direction: flow.direction == .incoming ? .incoming : .outgoing, startedAt: startedAt, historicalVerdict: verdict,
            historicalRuleID: decision?.action == report.disposition ? decision?.ruleID : nil)
    }
    /// Turns the report's cumulative counters into a delta for the traffic statistics. Counters that went backwards are ignored.
    private func recordTraffic(_ report: ProviderReport, userID: UInt32) {
        let id = report.flowID.uuidString
        let previous = cumulative[id] ?? TrafficCounter()
        let latest = report.observation.cumulative
        guard latest.sent >= previous.sent, latest.received >= previous.received else { return }
        cumulative[id] = latest
        traffic?.recordTraffic(
            userID: userID, flowID: id, bytesIn: latest.received - previous.received, bytesOut: latest.sent - previous.sent,
            closed: report.observation.closed)
    }
    /// The filter's report of flows without a decision, kept with the filter verification status, and the fail mode in force. A host
    /// that wires no setting answers `allow`, the default.
    func filterAvailability(_ report: FilterAvailabilityReport) async throws -> FilterAvailabilityReply {
        guard gate.begin() else { throw ServiceError.stopped }
        defer { gate.end() }
        let mode = await failMode?() ?? .allow
        verifier?.recordAvailability(report, failMode: mode, at: admission.currentTime)
        return FilterAvailabilityReply(failMode: mode)
    }

    // MARK: close

    /// Refuses new work, waits for every admitted call of this connection (flow and DNS) to end, then retires the flows it owns.
    /// Idempotent: a second close waits for the first.
    func close() async {
        if let closing { return await closing.value }
        gate.close()
        let task = Task { await self.retireAll() }
        closing = task
        await task.value
    }
    private func retireAll() async {
        await gate.closeAndWait()
        let ids = admitted
        admitted.removeAll()
        resolvedFlows.removeAll()
        admissionTimes.removeAll()
        reported.removeAll()
        cumulative.removeAll()
        for id in ids { await admission.retireProvider(flowID: id, owner: owner) }
    }
    private func forget(_ id: String) {
        resolvedFlows.removeValue(forKey: id)
        admissionTimes.removeValue(forKey: id)
        reported.removeValue(forKey: id)
        cumulative.removeValue(forKey: id)
    }
}
