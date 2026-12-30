import Foundation

/// The flows the filter holds paused until a decision arrives, and the rules for answering each one exactly once (SRP-PLAT-01): the
/// 256-flow cap, the provider's backstop, a verdict that comes before `handleNewFlow` has paused the flow, and late or duplicate
/// answers. It decides with values; the provider applies them to NetworkExtension and the bridge, on its one queue.
struct FlowDecisionTable<Flow> {
    /// One held flow.
    private struct Entry {
        let flow: Flow
        /// The uptime at which it arrived: a flow that outlives a bridge gets only the time that is left.
        let heldAt: TimeInterval
        let timeout: ClockTimer
        /// An alert was open for it when the service went away.
        var questionWasOpen = false
        /// `handleNewFlow` has returned `.pause()` for the flow. Before that a verdict is kept here for `handleNewFlow` to
        /// return itself, because a flow resumed before it was paused could stay paused with nothing to resume it (BUG-PLAT-05).
        var paused = false
        var early: FlowAnswer?
    }
    /// What `handleNewFlow` returns for a flow it handed to the bridge.
    enum Return: Equatable {
        /// Pause it: the answer comes later and resumes it.
        case pause
        /// The bridge answered before `handleNewFlow` returned; the flow is no longer held.
        case verdict(FlowAnswer)
        /// A stop removed it meanwhile: the framework owns the flow.
        case released
    }

    /// Flows held at once (F03); the next is refused with `pendingFull`.
    static var capacity: Int { 256 }
    /// How long the provider holds a flow before it gives up on the bridge (F08). Apple's SDK documents a 10-second UDP pause limit;
    /// leave a two-second margin.
    static func backstop(for transport: CapturedFlow.Transport) -> TimeInterval { transport == .tcp ? 30 : 8 }

    private var entries: [UUID: Entry] = [:]

    var count: Int { entries.count }
    func holds(_ id: UUID) -> Bool { entries[id] != nil }

    /// Why a new flow cannot be held, or nil when it can.
    func refusal(for id: UUID) -> NoDecision? {
        guard entries.count < Self.capacity else { return .pendingFull }
        guard entries[id] == nil else { return .duplicateFlow }
        return nil
    }
    /// Holds a flow that `refusal(for:)` accepted, with the timer that ends its wait.
    mutating func hold(_ id: UUID, flow: Flow, at now: TimeInterval, timeout: ClockTimer) {
        entries[id] = Entry(flow: flow, heldAt: now, timeout: timeout)
    }

    /// What `handleNewFlow` returns once the bridge has the flow; marks it paused when no verdict came first.
    mutating func returnFromNewFlow(_ id: UUID) -> Return {
        guard var entry = entries[id] else { return .released }
        guard let verdict = entry.early else {
            entry.paused = true
            entries[id] = entry
            return .pause
        }
        entries[id] = nil
        entry.timeout.cancel()
        return .verdict(verdict)
    }

    /// Takes the first answer for a held flow. Returns the flow to resume, or nil: when it is not held (late or duplicate answer,
    /// F11), or when `handleNewFlow` has not returned yet and will return the verdict itself.
    mutating func answer(_ id: UUID, with verdict: FlowAnswer) -> Flow? {
        guard var entry = entries[id] else { return nil }
        guard entry.paused else {
            if entry.early == nil { entry.early = verdict }
            entries[id] = entry
            return nil
        }
        entries[id] = nil
        entry.timeout.cancel()
        return entry.flow
    }

    /// Turns an allow that `handleNewFlow` has not returned yet into a deny, for a flow the policy forbids in between.
    mutating func revoke(_ id: UUID) {
        if entries[id]?.early?.verdict == .allow { entries[id]?.early = .deny }
    }

    /// Lets go of a paused flow that closed before its answer. Returns it, or nil when it is not held or not paused yet.
    mutating func close(_ id: UUID) -> Flow? {
        guard let entry = entries[id], entry.paused else { return nil }
        entries[id] = nil
        entry.timeout.cancel()
        return entry.flow
    }

    /// The held flows without an answer yet, which wait for the next bridge once theirs is gone (F09). The oldest come first: they had
    /// their place among the questions of their program, of which the service takes a limited number.
    var unanswered: [(id: UUID, flow: Flow)] {
        entries.filter { $0.value.early == nil }.sorted { $0.value.heldAt < $1.value.heldAt }.map { ($0.key, $0.value.flow) }
    }
    /// Remembers the flows an alert was open for when the bridge failed.
    mutating func noteOpenQuestions(_ ids: Set<UUID>) { for id in ids { entries[id]?.questionWasOpen = true } }
    func questionWasOpen(_ id: UUID) -> Bool { entries[id]?.questionWasOpen == true }
    /// What the next bridge has to know about a flow that waited before it was there.
    func earlierWait(of id: UUID, at now: TimeInterval) -> EarlierWait {
        entries[id].map { EarlierWait(duration: now - $0.heldAt, questionWasOpen: $0.questionWasOpen) } ?? .none
    }

    /// Lets go of every flow without resuming any (F10) and cancels their timers. Returns their identifiers.
    mutating func removeAll() -> [UUID] {
        let ids = Array(entries.keys)
        for entry in entries.values { entry.timeout.cancel() }
        entries.removeAll()
        return ids
    }
}

extension FlowDecisionTable: CustomReflectable {
    /// One child per held flow, so a debugger, and the provider tests that find the table by reflection, see the held flows.
    var customMirror: Mirror { Mirror(self, children: entries.map { (label: $0.key.uuidString, value: $0.value.flow as Any) }, displayStyle: .dictionary) }
}
