import Foundation
import PolicyCore
import PolicyWire

/// The coordinator's one aggregate of flows (SRP-SVC-01): the immutable record of every admitted flow, the prompts still waiting
/// with their deadlines and the flows each one stands for, the waiting prompts whose process the service has seen end, and which provider connection owns which
/// flow. A value the actor owns, so every change is one step of the actor; it decides nothing and announces nothing.
struct FlowLedger {
    struct Record {
        /// The flow as admitted, with the names it had then: a later policy judges the running connection by them.
        var flow: Flow
        var fingerprint: Data
        var evaluation: Evaluation
        /// The filter was told to end this connection.
        var isEnding = false
    }
    /// What makes two waiting connections one question: everything the policy looks at, and what it answered. Connections with a verified
    /// name are told apart by the name, so the addresses of one server make one prompt. A browser tries one site over TCP and over QUIC
    /// (both port 443) at the same time, which is one question as well.
    struct Question: Hashable {
        private let attempt: Data
        private let ruleID: String?
        private let hideFromMonitor: Bool

        /// - Parameter anyRun: also the same for the program started another time. For questions nobody waits for: their answer cannot be about
        ///   one run of the program.
        init(flow: Flow, evidence: Decision, anyRun: Bool = false) throws {
            var flow = flow
            if anyRun {
                flow.process.instanceID = nil
                flow.helper?.instanceID = nil
            }
            flow.id = ""
            flow.timestamp = Date(timeIntervalSince1970: 0)
            // The client's port changes with every attempt.
            if flow.direction == .incoming { flow.remotePort = nil } else { flow.localPort = nil }
            if flow.connectName != nil || flow.verifiedHostnames?.isEmpty == false { flow.remoteAddress = "" }
            if flow.remotePort == 443, flow.transport == .udp { flow.transport = .tcp }
            // macOS reports the name for one attempt and not for the next. Once it is verified it says nothing more.
            if let name = flow.assertedHostname.flatMap({ HostnameNormalizer.aceName($0, trailingDot: .stripOne) }),
                flow.verifiedHostnames?.contains(name) == true
            {
                flow.assertedHostname = nil
            }
            // Guesses that change with every lookup. What they decide is in the evidence.
            flow.suspectedHostnames = nil
            attempt = try FlowLedger.fingerprint(of: flow)
            ruleID = evidence.ruleID
            hideFromMonitor = evidence.hideFromMonitor
        }
    }
    /// A prompt and the flows that wait for its answer, the one it shows first. Never empty.
    private struct Waiting {
        var flows: [String]
        let question: Question?
        let deadline: Date
    }
    private(set) var records: [String: Record] = [:]
    private var waiting: [UUID: Waiting] = [:]
    private var questions: [Question: UUID] = [:]
    /// Prompts whose process the service has seen end. A process instance never comes back, so this only grows until the prompt
    /// is finished.
    private var ended = Set<UUID>()
    /// Provider leases: flow ID to the connection generation that admitted it.
    private var owners: [String: UUID] = [:]

    /// What identifies a flow: its encoding with sorted keys. A repeated admission must present the same bytes. The name on a connection to
    /// a DNS server is left out, because the coordinator removes it from macOS's own lookups (`withoutQueriedName`).
    static func fingerprint(of admitted: Flow) throws -> Data {
        var flow = admitted
        if flow.remotePort == 53 { flow.assertedHostname = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(flow)
    }

    // MARK: flows

    /// Records a newly admitted flow that needs no answer.
    mutating func admit(_ flow: Flow, fingerprint: Data, decision: ServiceDecision) {
        records[flow.id] = Record(flow: flow, fingerprint: fingerprint, evaluation: .decided(decision))
    }
    /// Records a newly admitted flow that waits for `prompt`: behind the flows already waiting for that prompt, or as the first until
    /// `deadline`. Without a `question` no later flow joins it.
    mutating func admit(_ flow: Flow, fingerprint: Data, asking prompt: Prompt, question: Question?, deadline: Date) {
        if waiting[prompt.token] != nil {
            waiting[prompt.token]?.flows.append(flow.id)
        } else {
            waiting[prompt.token] = Waiting(flows: [flow.id], question: question, deadline: deadline)
            if let question { questions[question] = prompt.token }
        }
        records[flow.id] = Record(flow: flow, fingerprint: fingerprint, evaluation: .pending(prompt))
    }
    mutating func replace(_ flowID: String, with record: Record) { records[flowID] = record }
    /// Replaces the facts of an admitted flow; its evaluation stays.
    mutating func setFlow(_ flow: Flow, fingerprint: Data) {
        records[flow.id]?.flow = flow
        records[flow.id]?.fingerprint = fingerprint
    }
    func decision(for flowID: String) -> ServiceDecision? {
        guard case .decided(let result) = records[flowID]?.evaluation else { return nil }
        return result
    }
    /// Forgets a flow and its lease. Returns true when it was still waiting for an answer.
    mutating func retire(_ flowID: String) -> Bool {
        owners.removeValue(forKey: flowID)
        guard let record = records.removeValue(forKey: flowID), case .pending(let prompt) = record.evaluation else { return false }
        stopWaiting(flowID, for: prompt.token)
        return true
    }
    /// Takes one flow from its prompt. The next flow takes its place; the last one takes the prompt with it.
    private mutating func stopWaiting(_ flowID: String, for token: UUID) {
        waiting[token]?.flows.removeAll { $0 == flowID }
        guard let left = waiting[token], left.flows.isEmpty else { return }
        waiting.removeValue(forKey: token)
        ended.remove(token)
        if let question = left.question { questions.removeValue(forKey: question) }
    }

    // MARK: waiting prompts

    var promptCount: Int { waiting.count }
    /// Every waiting prompt, in an order that does not depend on the dictionary's.
    var tokens: [UUID] { waiting.keys.sorted { $0.uuidString < $1.uuidString } }
    /// The prompt that already asks `question`.
    func token(asking question: Question) -> UUID? { questions[question] }
    /// How many flows wait for an answer, and how many of them belong to `flow`'s program and user.
    func waitingFlows(like flow: Flow) -> (all: Int, ofProgram: Int) {
        var all = 0
        var ofProgram = 0
        for item in waiting.values {
            all += item.flows.count
            // The flows of one prompt are of one program and one user.
            let first = item.flows.first.flatMap(prompt(ofFlow:))?.flow
            if first?.process.path == flow.process.path, first?.userID == flow.userID { ofProgram += item.flows.count }
        }
        return (all, ofProgram)
    }
    private func prompt(ofFlow flowID: String) -> Prompt? {
        guard case .pending(let prompt) = records[flowID]?.evaluation else { return nil }
        return prompt
    }
    /// The waiting prompt behind `token`, for the flow it shows.
    func waitingPrompt(_ token: UUID) -> Prompt? {
        guard let item = waiting[token], var prompt = item.flows.first.flatMap(prompt(ofFlow:)) else { return nil }
        if item.flows.count > 1 { prompt.attempts = item.flows.count }
        return prompt
    }
    /// The prompt of every flow that waits for `token`, each for its own flow.
    func waitingFlows(for token: UUID) -> [Prompt] { waiting[token]?.flows.compactMap(prompt(ofFlow:)) ?? [] }
    /// Every waiting prompt `audience` may answer (everyone's when nil), with `processEnded` filled in, in no particular order.
    func prompts(for audience: PromptAudience?) -> [Prompt] {
        waiting.keys.compactMap { token in
            guard var prompt = waitingPrompt(token), audience?.includes(prompt) != false else { return nil }
            prompt.processEnded = ended.contains(token)
            return prompt
        }
    }
    /// The waiting prompts `audience` may answer whose process has ended.
    func endedPrompts(for audience: PromptAudience) -> [Prompt] {
        ended.compactMap { token in
            guard let prompt = waitingPrompt(token), audience.includes(prompt) else { return nil }
            return prompt
        }
    }
    func hasEnded(_ token: UUID) -> Bool { ended.contains(token) }
    /// Asks `isAlive` about every waiting prompt of `audience` (of everyone when nil) not yet known to have ended, and remembers
    /// the ones whose process is gone. Returns how many were newly found.
    mutating func noteEndedProcesses(for audience: PromptAudience?, isAlive: (String) -> Bool?) -> Int {
        var found = 0
        for token in waiting.keys where !ended.contains(token) {
            guard let prompt = waitingPrompt(token), audience?.includes(prompt) != false,
                let instance = prompt.flow.process.instanceID, isAlive(instance) == false
            else { continue }
            ended.insert(token)
            found += 1
        }
        return found
    }
    /// Tokens whose deadline is at or before `now`.
    func expired(at now: Date) -> [UUID] { waiting.filter { $0.value.deadline <= now }.map(\.key) }
    var nextDeadline: Date? { waiting.values.map(\.deadline).min() }
    /// Ends the wait of one flow with the decision `decide` builds from its prompt. A decision without evidence keeps the prompt's own, so
    /// the original ask stays on record. Returns the final decision, or nil when the flow is not waiting.
    mutating func finish(flow flowID: String, _ decide: (Prompt) -> ServiceDecision) -> ServiceDecision? {
        guard let prompt = prompt(ofFlow: flowID) else { return nil }
        var result = decide(prompt)
        if result.policyEvidence == nil { result.policyEvidence = prompt.policyEvidence }
        records[flowID]?.evaluation = .decided(result)
        stopWaiting(flowID, for: prompt.token)
        return result
    }

    // MARK: provider leases

    /// Whether `owner` may admit `flowID`: nobody holds it yet, or `owner` does.
    func mayLease(_ flowID: String, to owner: UUID) -> Bool { owners[flowID] == nil || owners[flowID] == owner }
    func isLeased(_ flowID: String, to owner: UUID) -> Bool { owners[flowID] == owner }
    mutating func lease(_ flowID: String, to owner: UUID) { owners[flowID] = owner }

    // MARK: running connections

    /// Marks every allowed connection of a provider that `isForbidden` picks, once, and returns them by provider connection.
    mutating func endRunning(where isForbidden: (Flow) -> Bool) -> [UUID: [String]] {
        var ending: [UUID: [String]] = [:]
        for (flowID, owner) in owners {
            guard let record = records[flowID], !record.isEnding, case .decided(let decision) = record.evaluation, decision.action == .allow,
                isForbidden(record.flow)
            else { continue }
            records[flowID]?.isEnding = true
            ending[owner, default: []].append(flowID)
        }
        return ending
    }
}

extension Flow {
    /// Whether a rule made from `other` that names its address or protocol covers this flow too.
    func hasTarget(of other: Flow) -> Bool { remoteAddress == other.remoteAddress && transport == other.transport }
}
