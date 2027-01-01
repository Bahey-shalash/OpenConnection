import Foundation
import PolicyCore
import PolicyWire

/// The questions of people whose Focus holds them. The connection is refused and may try again; equal ones are one entry. In memory only: a
/// restart of the service forgets them, and a program that still wants to connect asks again after the Focus.
struct HeldQuestions {
    private struct Entry {
        let question: FlowLedger.Question
        let prompt: Prompt
        var attempts = 1
        var counted: Prompt {
            var prompt = prompt
            if attempts > 1 { prompt.attempts = attempts }
            return prompt
        }
    }
    /// The questions kept for one person, as many as the app keeps of questions that came too late. Past it, one of the program with the most goes.
    static let maximum = 20
    /// Who holds questions now, and whether also those of macOS's own services (`ProfileInputs.questionHolders`).
    private(set) var holders: [UInt32: Bool] = [:]
    /// Oldest first.
    private var entries: [UInt32: [Entry]] = [:]

    mutating func setHolders(_ new: [UInt32: Bool]) { holders = new }

    /// Who holds the questions about `flow`: its owner, or for a service of macOS an administrator who is logged in.
    func holder(of flow: Flow) -> UInt32? {
        if holders[flow.userID] != nil { return flow.userID }
        guard SystemAccounts.contains(flow.userID) else { return nil }
        return holders.filter(\.value).keys.min()
    }

    /// Counts another attempt of a question held already. False when it is a new one.
    mutating func isRepeated(_ question: FlowLedger.Question, for holder: UInt32) -> Bool {
        guard let index = entries[holder]?.firstIndex(where: { $0.question == question }) else { return false }
        entries[holder]?[index].attempts += 1
        return true
    }
    mutating func hold(_ prompt: Prompt, question: FlowLedger.Question, for holder: UInt32) {
        var held = entries[holder] ?? []
        if held.count >= Self.maximum { Self.dropOne(from: &held) }
        held.append(Entry(question: question, prompt: prompt))
        entries[holder] = held
    }
    /// One program that tries many servers must not push out the questions of the others.
    private static func dropOne(from held: inout [Entry]) {
        let counts = Dictionary(held.map { ($0.prompt.flow.process.path, 1) }, uniquingKeysWith: +)
        guard let most = counts.values.max(), let index = held.firstIndex(where: { counts[$0.prompt.flow.process.path] == most }) else { return }
        held.remove(at: index)
    }

    func count(for userID: UInt32) -> Int { entries[userID]?.count ?? 0 }
    /// The questions of a person who holds none now, and forgets them.
    mutating func take(for userID: UInt32) -> [Prompt] {
        guard holders[userID] == nil else { return [] }
        return entries.removeValue(forKey: userID)?.map(\.counted) ?? []
    }
}

extension PolicyCoordinator {
    /// Whose Focus holds questions from now on, with whether those of macOS's own services wait too. Questions already on screen stay.
    func setQuestionHolders(_ holders: [UInt32: Bool]) { held.setHolders(holders) }
    func heldQuestionCount(for userID: UInt32) -> Int { held.count(for: userID) }

    /// The questions held for `userID` that nothing answers by now, once the Focus ended; the service forgets them all.
    func takeHeldQuestions(for userID: UInt32) -> [Prompt] {
        held.take(for: userID).filter { prompt in
            var flow = prompt.flow
            flow.timestamp = currentTime
            let engine = engines.compiled(for: flow.userID).engine
            if case .ask = verdicts.verdict(for: flow, identityChange: nil, occasion: .admission(pendingFull: false), policy: { engine.preview(flow) }) {
                return true
            }
            return false
        }
    }
}
