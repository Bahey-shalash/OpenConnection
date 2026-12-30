import Clocks
import Foundation
import Observation

/// Lets the person change their mind. What they do to rules, lists and profiles goes through `perform`, and Edit > Undo (Command-Z) takes it
/// back, as often as they like. So the app does not ask "Are you sure?" before a change that can be taken back.
@MainActor @Observable public final class ChangeHistory {
    /// The last thing that was done, said in the strip at the bottom of the window.
    public struct Said: Equatable, Identifiable, Sendable {
        public let id: Int
        public let text: String
        /// Whether the strip offers to take it back.
        public let offersUndo: Bool
    }
    private struct Step {
        let name: String
        let change: PolicyChange
    }
    public private(set) var said: Said?
    /// How long the strip stays, and how many changes can be taken back.
    static let shows: TimeInterval = 8
    static let steps = 50
    /// A list with more entries than this is downloaded or imported again instead: sending all of it back would hold up the service.
    static let largest = 5_000

    private var done: [Step] = []
    private var undone: [Step] = []
    private let repository: RuleRepository
    private let clock: any WallClock
    @ObservationIgnored private var isPerforming = false
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private var isHeld = false
    /// Called after a change was taken back or made again.
    @ObservationIgnored var onChange: () -> Void = {}

    init(repository: RuleRepository, clock: any WallClock) {
        self.repository = repository
        self.clock = clock
        repository.onReplaced = { [weak self] in self?.forget() }
    }

    /// The whole configuration was replaced (a file, a backup, the service): the steps belong to rules that are no longer there.
    func forget() {
        done = []
        undone = []
        if said?.offersUndo == true { hush() }
    }

    /// The names of the changes that Undo and Redo would act on, for the Edit menu.
    public var undoName: String? { done.last?.name }
    public var redoName: String? { undone.last?.name }

    /// Makes a change that can be taken back. `name` is its name in the Edit menu ("Delete Rule"). With `saying` the strip shows it as well:
    /// for something that leaves the screen, or happens where the person is not looking. A change inside a change belongs to the outer one.
    @discardableResult public func perform<Result>(_ name: String, saying text: String? = nil, _ change: () throws -> Result) rethrows -> Result {
        guard !isPerforming else { return try change() }
        isPerforming = true
        defer { isPerforming = false }
        let before = repository.mark
        let partial = Set((before.policy.groups ?? []).map(\.id).filter { repository.link?.isPartial(blocklist: $0) == true })
        let result: Result
        do { result = try change() } catch {
            // What was done before it failed can be taken back as well.
            remember(PolicyChange(from: before, to: repository.mark), as: name, saying: nil, partial: partial)
            throw error
        }
        remember(PolicyChange(from: before, to: repository.mark), as: name, saying: text, partial: partial)
        return result
    }
    private func remember(_ made: PolicyChange, as name: String, saying text: String?, partial: Set<String>) {
        guard !made.isEmpty else { return }
        undone = []
        // Of a list that the service sent only in part, the rest of the entries is not known here and could not come back.
        let canGoBack = made.rules.count <= Self.largest && !made.groups.contains { $0.new == nil && partial.contains($0.id) }
        if canGoBack { done = Array((done + [Step(name: name, change: made)]).suffix(Self.steps)) } else { done = [] }
        if let text { say(text, offersUndo: canGoBack) } else { hush() }
    }

    public func undo() {
        guard let step = done.last, let outcome = apply(step.change.inverse) else { return }
        done.removeLast()
        if outcome != .nothing { undone.append(step) }
        say(Self.sentence(tr("Undone: %@", step.name), outcome))
    }
    public func redo() {
        guard let step = undone.last, let outcome = apply(step.change) else { return }
        undone.removeLast()
        if outcome != .nothing { done.append(step) }
        say(Self.sentence(tr("Done again: %@", step.name), outcome), offersUndo: outcome != .nothing)
    }
    private static func sentence(_ text: String, _ outcome: PolicyChange.Outcome) -> String {
        switch outcome {
        case .whole: text
        case .part: tr("%@. What was changed since then stays.", text)
        case .nothing: tr("This was changed again in the meantime, so it stays as it is now.")
        }
    }
    /// Nil when the change was refused. The strip then says why, and the step waits.
    private func apply(_ change: PolicyChange) -> PolicyChange.Outcome? {
        do {
            let outcome = try repository.apply(change)
            onChange()
            return outcome
        } catch {
            say(errorText(error))
            return nil
        }
    }

    /// Says in the strip what happened, for `shows` seconds. For a change of the rules, `perform(_:saying:)` says it.
    public func say(_ text: String, offersUndo: Bool = false) {
        count += 1
        let mine = count
        said = Said(id: mine, text: text, offersUndo: offersUndo)
        fade(mine)
    }
    /// The pointer is on the strip: it stays, so that Undo does not leave from under the hand. Its time starts again once the pointer is gone.
    func hold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        if let said { fade(said.id) }
    }
    private func fade(_ mine: Int) {
        fading?.cancel()
        guard !isHeld else { return }
        fading = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.shows)) != nil, let self, self.count == mine, !self.isHeld else { return }
            self.said = nil
        }
    }
    /// Takes the strip away.
    public func hush() {
        fading?.cancel()
        isHeld = false  // the pointer cannot leave a strip that is gone
        said = nil
    }
}
