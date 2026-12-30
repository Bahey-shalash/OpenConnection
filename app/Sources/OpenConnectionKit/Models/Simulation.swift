import Foundation
import Observation
import PolicyCore
import PolicyWire
import Synchronization

/// Routes alert traffic to the live service when one is connected, and to the synthetic queue otherwise.
public final class RoutingPromptSource: PromptSource {
    private let service = Mutex<(any PromptSource)?>(nil)
    public let simulated = SimulatedPromptSource()
    public init() {}
    public func setService(_ s: (any PromptSource)?) { service.withLock { $0 = s } }
    private func current() -> (any PromptSource)? { service.withLock { $0 } }
    public func fetchRequests() async throws -> [AlertRequest] {
        let local = try await simulated.fetchRequests()
        guard let service = current() else { return local }
        return try await service.fetchRequests() + local
    }
    public func storesRules(for request: AlertRequest) async -> Bool {
        if (try? await simulated.fetchRequests().contains(where: { $0.id == request.id })) == true { return false }
        guard let service = current() else { return false }
        return await service.storesRules(for: request)
    }
    public func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
        guard let service = current() else { throw StoreError.invalid(tr("The service is not connected.")) }
        return try await service.resolveIdentityChange(request, action: action)
    }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome {
        if (try? await simulated.fetchRequests().contains(where: { $0.id == request.id })) == true {
            return try await respond(to: request, action: action, rule: rule)
        }
        guard let service = current() else { throw StoreError.invalid(tr("The service is not connected.")) }
        return try await service.respond(to: request, action: action, rule: rule, rememberIdentity: rememberIdentity)
    }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        if (try? await simulated.fetchRequests().contains(where: { $0.id == request.id })) == true {
            try await simulated.respond(to: request, action: action)
            return PromptOutcome()
        }
        guard let service = current() else { throw StoreError.invalid(tr("The service is not connected.")) }
        return try await service.respond(to: request, action: action, rule: rule)
    }
    public func cancelsViaService(_ request: AlertRequest) async -> Bool {
        if (try? await simulated.fetchRequests().contains(where: { $0.id == request.id })) == true { return false }
        guard let service = current() else { return false }
        return await service.cancelsViaService(request)
    }
    public func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] {
        guard let service = current(), await cancelsViaService(request) else { return [request.id] }
        return try await service.cancel(request, includeOthers: includeOthers)
    }
    public func cancelAllEnded() async throws -> [UUID] { try await current()?.cancelAllEnded() ?? [] }
    public func respond(to request: AlertRequest, action: Action) async throws {
        if try await simulated.fetchRequests().contains(where: { $0.id == request.id }) {
            try await simulated.respond(to: request, action: action)
            return
        }
        guard let service = current() else { throw StoreError.invalid(tr("The service is not connected.")) }
        try await service.respond(to: request, action: action)
    }
}

/// Synthetic connection workspace. It evaluates made-up flows against the real rule store and never touches the network.
@MainActor @Observable public final class Simulation {
    public struct Entry: Identifiable, Sendable {
        public let flow: Flow
        public let decision: Decision
        public let answeredAs: Action?
        public var id: String { flow.id }
    }
    public let store: RuleStore
    public var flows: [Flow] = []
    public private(set) var entries: [Entry] = []
    public var processPath = "/Applications/Example.app/Contents/MacOS/Example"
    public var hostname = "example.com"
    public var address = "203.0.113.10"
    public var port = "443"
    /// What went wrong, or how many connections were tried. Empty until the rules were asked once.
    public private(set) var notice = ""
    /// What went wrong, alone: the page says it aloud, and the number of tries never, which would drown the answer.
    public private(set) var problem: String?
    public var selectedAction: Action = .deny
    private var answers: [String: Action] = [:]
    public var onDecision: ((Flow, Decision) -> Void)?
    private weak var router: RoutingPromptSource?
    private weak var alerts: AlertCoordinator?

    public init(store: RuleStore, router: RoutingPromptSource? = nil, alerts: AlertCoordinator? = nil) {
        self.store = store
        self.router = router
        self.alerts = alerts
    }
    /// Takes an app dropped or chosen: the rules are about the program inside it.
    public func use(app path: String) {
        processPath = path.hasSuffix(".app") ? Bundle(path: path)?.executablePath ?? path : path
    }
    /// Takes a site or an address that was dropped.
    public func use(site name: String) {
        if IPAddressSyntax.isValid(name) {
            address = name
            hostname = ""
        } else {
            hostname = name
        }
    }
    /// What is wrong with what is typed, said beside the field.
    public var addressProblem: String? { IPAddressSyntax.isValid(address) ? nil : tr("Enter an IP address, for example 203.0.113.10.") }
    public var portProblem: String? { UInt16(port) == nil ? tr("Port must be 0-65535.") : nil }
    public var canSimulate: Bool { addressProblem == nil && portProblem == nil }

    public func addDomainRule() {
        let value = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        var rule = Rule(id: UUID().uuidString, action: selectedAction, destination: Destination(.domain, value))
        rule.process = IdentityPattern(path: processPath)
        do {
            _ = try store.add(rule)
            refresh()
        } catch { fail(errorText(error)) }
    }
    public func simulate() {
        guard let remotePort = UInt16(port) else {
            fail(tr("Port must be 0-65535."))
            return
        }
        var flow = Flow(
            id: UUID().uuidString, process: ProcessIdentity(path: processPath, instanceID: "sim-instance-\(processPath)"), userID: 501, direction: .outgoing,
            transport: .tcp, remoteAddress: address, remotePort: remotePort, verifiedHostnames: hostname.isEmpty ? [] : [hostname],
            profileID: store.activeProfileID, timestamp: store.now)
        flow.loginSessionID = "sim-session"
        flow.bootID = "sim-boot"
        flows.insert(flow, at: 0)
        refresh()
    }
    public func recordAnswer(request: AlertRequest, action: Action) {
        answers[request.flowID] = action
        refresh()
    }

    /// Re-evaluates every synthetic flow. Ask results become pending alerts in simulated mode.
    public func refresh() {
        // Called after every change of the rules, and building the engine for nothing costs a quiet app time and memory.
        guard !flows.isEmpty else {
            entries = []
            notice = tr("Tried nothing yet. No real connection is ever touched.")
            problem = nil
            return
        }
        do {
            let policy = try store.configuration.policy(forProfile: store.activeProfileID)
            var engine = try PolicyEngine(policy: policy)
            var list: [Entry] = []
            for flow in flows {
                let d = engine.evaluate(flow)
                list.append(Entry(flow: flow, decision: d, answeredAs: d.action == .ask ? answers[flow.id] : nil))
                onDecision?(flow, d)
                if let id = d.ruleID, d.action != .ask { store.recordUse(ruleID: id) }
            }
            entries = list
            let pending = list.filter { $0.decision.action == .ask && $0.answeredAs == nil && $0.flow.id == flows.first?.id && store.mode == .interactive }
            for p in pending { enqueueAlert(for: p.flow, evidence: p.decision) }
            notice = tr("Tried %lld made-up connections. No real connection was touched.", count: flows.count)
            problem = nil
        } catch { fail(errorText(error)) }
    }
    private func fail(_ text: String) {
        notice = text
        problem = text
    }
    private func enqueueAlert(for flow: Flow, evidence: Decision) {
        let request = AlertRequest(
            flowID: flow.id, processPath: flow.process.path, remoteAddress: flow.remoteAddress, remotePort: flow.remotePort, transport: flow.transport,
            direction: flow.direction, verifiedHostnames: flow.verifiedHostnames ?? [], userID: flow.userID, processInstanceID: flow.process.instanceID,
            loginSessionID: flow.loginSessionID, bootID: flow.bootID, createdAt: store.now,
            evidenceReason: evidence.reason)
        guard let router, let alerts else { return }
        Task {
            await router.simulated.enqueue(request)
            alerts.enqueue(request)
        }
    }
}
