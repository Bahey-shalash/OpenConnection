import Foundation

/// Allowed connections the policy no longer lets run, kept per provider connection until its filter collects them. The filter leaves one
/// call open (`ProviderRPC.flowsToEnd`), so an ending reaches it at once and an idle filter asks nothing. A value the coordinator owns.
struct FlowEndings {
    /// Flows handed over per call, which keeps the answer below the size the filter accepts.
    static let batch = 1_000
    private var due: [UUID: [String]] = [:]
    private var calls: [UUID: CheckedContinuation<[String], Never>] = [:]

    mutating func add(_ flowIDs: [String], for owner: UUID) {
        guard !flowIDs.isEmpty else { return }
        due[owner, default: []] += flowIDs
        guard let call = calls.removeValue(forKey: owner) else { return }
        call.resume(returning: take(for: owner))
    }
    /// Answers `call` at once when endings are due, else with the next ones. A provider has one open call; an earlier one ends empty.
    mutating func answer(_ call: CheckedContinuation<[String], Never>, for owner: UUID) {
        calls.removeValue(forKey: owner)?.resume(returning: [])
        if due[owner] == nil { calls[owner] = call } else { call.resume(returning: take(for: owner)) }
    }
    /// Answers every open call with nothing to end: the filter asks for the protection in force after each answer, so it learns of a change
    /// although no connection opens or ends.
    mutating func wake() {
        let open = calls
        calls = [:]
        for call in open.values { call.resume(returning: []) }
    }
    /// Forgets a provider connection that closes and ends its open call.
    mutating func forget(_ owner: UUID) {
        due.removeValue(forKey: owner)
        calls.removeValue(forKey: owner)?.resume(returning: [])
    }
    private mutating func take(for owner: UUID) -> [String] {
        let all = due.removeValue(forKey: owner) ?? []
        if all.count > Self.batch { due[owner] = Array(all.dropFirst(Self.batch)) }
        return Array(all.prefix(Self.batch))
    }
}
