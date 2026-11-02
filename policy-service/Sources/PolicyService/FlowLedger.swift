import Foundation
import PolicyCore
import PolicyWire

/// The coordinator's one aggregate of flows (SRP-SVC-01): the immutable record of every admitted flow, the prompts still waiting
/// with their deadlines, the waiting prompts whose process the service has seen end, and which provider connection owns which
/// flow. A value the actor owns, so every change is one step of the actor; it decides nothing and announces nothing.
struct FlowLedger {
    struct Record {
        var fingerprint: Data
        var evaluation: Evaluation
    }
    private(set) var records: [String: Record] = [:]
    /// Waiting prompts: token to flow ID.
    private(set) var waiting: [UUID: String] = [:]
    private var deadlines: [UUID: Date] = [:]
    /// Prompts whose process the service has seen end. A process instance never comes back, so this only grows until the prompt
    /// is finished.
    private var ended = Set<UUID>()
    /// Provider leases: flow ID to the connection generation that admitted it.
    private var owners: [String: UUID] = [:]

    /// What identifies a flow: its encoding with sorted keys. A repeated admission must present the same bytes.
    static func fingerprint(of flow: Flow) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return try encoder.encode(flow)
    }

    // MARK: flows

    /// Records a newly admitted flow. A pending evaluation also waits until `deadline`.
    mutating func admit(_ flowID: String, fingerprint: Data, evaluation: Evaluation, deadline: Date) {
        if case .pending(let prompt) = evaluation {
            waiting[prompt.token] = flowID
            deadlines[prompt.token] = deadline
        }
        records[flowID] = Record(fingerprint: fingerprint, evaluation: evaluation)
    }
    mutating func replace(_ flowID: String, with record: Record) { records[flowID] = record }
    mutating func setFingerprint(_ fingerprint: Data, of flowID: String) { records[flowID]?.fingerprint = fingerprint }
    func decision(for flowID: String) -> ServiceDecision? {
        guard case .decided(let result) = records[flowID]?.evaluation else { return nil }
        return result
    }
    /// Forgets a flow and its lease. Returns true when it still had a waiting prompt.
    mutating func retire(_ flowID: String) -> Bool {
        owners.removeValue(forKey: flowID)
        var hadPrompt = false
        if case .pending(let prompt) = records[flowID]?.evaluation {
            waiting.removeValue(forKey: prompt.token)
            deadlines.removeValue(forKey: prompt.token)
            ended.remove(prompt.token)
            hadPrompt = true
        }
        records.removeValue(forKey: flowID)
        return hadPrompt
    }

    // MARK: waiting prompts

    /// The waiting prompt behind `token` and its flow.
    func waitingPrompt(_ token: UUID) -> (flowID: String, prompt: Prompt)? {
        guard let id = waiting[token], case .pending(let prompt) = records[id]?.evaluation else { return nil }
        return (id, prompt)
    }
    /// Every waiting prompt of `principal` (of everyone when nil), with `processEnded` filled in, in no particular order.
    func prompts(of principal: AgentPrincipal?) -> [Prompt] {
        waiting.compactMap { token, id in
            guard case .pending(var prompt) = records[id]?.evaluation, principal == nil || prompt.principal == principal else { return nil }
            prompt.processEnded = ended.contains(token)
            return prompt
        }
    }
    /// The waiting prompts of `principal` whose process has ended.
    func endedPrompts(of principal: AgentPrincipal) -> [Prompt] {
        waiting.compactMap { token, id in
            guard ended.contains(token), case .pending(let prompt) = records[id]?.evaluation, prompt.principal == principal else { return nil }
            return prompt
        }
    }
    func hasEnded(_ token: UUID) -> Bool { ended.contains(token) }
    /// Asks `isAlive` about every waiting prompt of `principal` (of everyone when nil) not yet known to have ended, and remembers
    /// the ones whose process is gone. Returns how many were newly found.
    mutating func noteEndedProcesses(of principal: AgentPrincipal?, isAlive: (String) -> Bool?) -> Int {
        var found = 0
        for (token, id) in waiting where !ended.contains(token) {
            guard case .pending(let prompt) = records[id]?.evaluation, principal == nil || prompt.principal == principal,
                let instance = prompt.flow.process.instanceID, isAlive(instance) == false
            else { continue }
            ended.insert(token)
            found += 1
        }
        return found
    }
    /// Tokens whose deadline is at or before `now`.
    func expired(at now: Date) -> [UUID] { deadlines.filter { $0.value <= now }.map(\.key) }
    var nextDeadline: Date? { deadlines.values.min() }
    /// Ends a waiting prompt with the decision `decide` builds from it. A decision without evidence keeps the prompt's own, so
    /// the original ask stays on record. Returns the prompt and the final decision, or nil when the token is not waiting.
    mutating func finish(_ token: UUID, _ decide: (Prompt) -> ServiceDecision) -> (prompt: Prompt, decision: ServiceDecision)? {
        guard let id = waiting.removeValue(forKey: token), var record = records[id], case .pending(let prompt) = record.evaluation else { return nil }
        deadlines.removeValue(forKey: token)
        ended.remove(token)
        var result = decide(prompt)
        if result.policyEvidence == nil { result.policyEvidence = prompt.policyEvidence }
        record.evaluation = .decided(result)
        records[id] = record
        return (prompt, result)
    }

    // MARK: provider leases

    /// Whether `owner` may admit `flowID`: nobody holds it yet, or `owner` does.
    func mayLease(_ flowID: String, to owner: UUID) -> Bool { owners[flowID] == nil || owners[flowID] == owner }
    func isLeased(_ flowID: String, to owner: UUID) -> Bool { owners[flowID] == owner }
    mutating func lease(_ flowID: String, to owner: UUID) { owners[flowID] = owner }
}
