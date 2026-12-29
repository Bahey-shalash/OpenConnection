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
    /// Why a change could not be taken back.
    public var problem: String?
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
    /// Called after a change was taken back or made again.
    @ObservationIgnored var onChange: () -> Void = {}

    init(repository: RuleRepository, clock: any WallClock) {
        self.repository = repository
        self.clock = clock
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
        let result = try change()
        let made = PolicyChange(from: before, to: repository.mark)
        guard !made.isEmpty else { return result }
        undone = []
        let canGoBack = made.rules.count <= Self.largest
        if canGoBack { done = Array((done + [Step(name: name, change: made)]).suffix(Self.steps)) } else { done = [] }
        if let text { say(text, offersUndo: canGoBack) } else { hush() }
        return result
    }

    public func undo() {
        guard let step = done.last, apply(step.change.inverse) else { return }
        done.removeLast()
        undone.append(step)
        say(tr("Undone: %@", step.name))
    }
    public func redo() {
        guard let step = undone.last, apply(step.change) else { return }
        undone.removeLast()
        done.append(step)
        say(tr("Done again: %@", step.name), offersUndo: true)
    }
    private func apply(_ change: PolicyChange) -> Bool {
        do {
            try repository.apply(change)
            onChange()
            return true
        } catch {
            problem = errorText(error)
            return false
        }
    }

    /// Says in the strip what happened, for `shows` seconds. For a change of the rules, `perform(_:saying:)` says it.
    public func say(_ text: String, offersUndo: Bool = false) {
        count += 1
        let mine = count
        said = Said(id: mine, text: text, offersUndo: offersUndo)
        fading?.cancel()
        fading = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: Self.shows)) != nil, let self, self.count == mine else { return }
            self.said = nil
        }
    }
    /// Takes the strip away.
    public func hush() {
        fading?.cancel()
        said = nil
    }
}
