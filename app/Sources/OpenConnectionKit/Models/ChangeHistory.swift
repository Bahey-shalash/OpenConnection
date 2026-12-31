import Clocks
import Foundation
import Observation

/// Lets the person change their mind. What they do to rules, lists, profiles and the preset goes through `perform`, and Edit > Undo (Command-Z) takes it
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
        let work: Work
    }
    private enum Work {
        case rules(PolicyChange)
        /// A removal in Settings, which the rules know nothing about.
        case settings(SettingStep)
    }
    public private(set) var said: Said?
    /// How long the strip stays, how often it looks for the pointer meanwhile, and how many changes can be taken back.
    static let shows: TimeInterval = 8
    static let looks: TimeInterval = 1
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
    /// The strips on screen, one for each open window: whether the pointer is on it.
    @ObservationIgnored private var strips: [ObjectIdentifier: () -> Bool] = [:]
    /// Called after a change was taken back or made again, and after a preset was chosen.
    @ObservationIgnored var onChange: () -> Void = {}
    /// Says for VoiceOver what the strip shows: once, however many windows show it.
    @ObservationIgnored var speak: (String) -> Void = { _ in }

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
        try perform(name, telling: { _ in text }, change)
    }
    /// The same when only the result tells what there is to say.
    @discardableResult func perform<Result>(_ name: String, telling text: (Result) -> String?, _ change: () throws -> Result) rethrows -> Result {
        guard !isPerforming else { return try change() }
        isPerforming = true
        defer { isPerforming = false }
        let before = repository.mark
        let link = repository.link
        let partial = Set((before.policy.groups ?? []).map(\.id).filter { link?.isPartial(blocklist: $0) == true }).union(link?.pausedLists ?? [])
        let result: Result
        do { result = try change() } catch {
            // What was done before it failed can be taken back as well.
            remember(PolicyChange(from: before, to: repository.mark), as: name, saying: nil, partial: partial)
            throw error
        }
        remember(PolicyChange(from: before, to: repository.mark), as: name, saying: text(result), partial: partial)
        return result
    }
    private func remember(_ made: PolicyChange, as name: String, saying text: String?, partial: Set<String>) {
        guard !made.isEmpty else { return }
        undone = []
        // Of a list that the service sent only in part, or left out itself, the rest of the entries is not known here and could not come back.
        let canGoBack = made.rules.count <= Self.largest && !made.groups.contains { $0.new == nil && partial.contains($0.id) }
        if canGoBack { push(Step(name: name, work: .rules(made))) } else { done = [] }
        if let text { say(text, offersUndo: canGoBack) } else { hush() }
    }

    private func push(_ step: Step) { done = Array((done + [step]).suffix(Self.steps)) }
    /// A change of the settings that was just made and can be taken back.
    func record(_ name: String, saying text: String, _ step: SettingStep) {
        undone = []
        push(Step(name: name, work: .settings(step)))
        say(text, offersUndo: true)
    }

    public func undo() {
        guard let step = done.last, let outcome = run(step.work, back: true) else { return }
        done.removeLast()
        if outcome != .nothing { undone.append(step) }
        say(Self.sentence(tr("Undone: %@", step.name), outcome))
    }
    public func redo() {
        guard let step = undone.last, let outcome = run(step.work, back: false) else { return }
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
    private func run(_ work: Work, back: Bool) -> PolicyChange.Outcome? {
        do {
            let outcome: PolicyChange.Outcome
            switch work {
            case .rules(let change): outcome = try repository.apply(back ? change.inverse : change)
            case .settings(let step):
                guard repository.settings.security.allowSettingsEditing else {
                    say(tr("Settings editing is turned off in Security. Re-enable it there."))
                    return nil
                }
                // What is changed while the service is away would be overwritten when it returns.
                guard repository.link?.serviceAway != true else {
                    say(RuleRepository.serviceAwayMessage)
                    return nil
                }
                outcome = (back ? step.back : step.again)(&repository.settings) ? .whole : .nothing
            }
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
        speak(text)
        fade(mine)
    }
    /// A strip came on screen (`isUnderPointer` tells whether the pointer is on it), or left it (nil).
    func watch(_ strip: ObjectIdentifier, isUnderPointer: (() -> Bool)?) { strips[strip] = isUnderPointer }
    /// While the pointer is on it the strip stays, so that Undo does not leave from under the hand. Its time starts again once the pointer is
    /// gone. It asks where the pointer is instead of waiting to be told: macOS does not report a pointer that lies still where the strip came up.
    private func fade(_ mine: Int) {
        fading?.cancel()
        fading = Task { [weak self, clock] in
            var alone: TimeInterval = 0
            while alone < Self.shows {
                guard (try? await clock.sleep(for: Self.looks)) != nil, let self, self.count == mine else { return }
                alone = self.strips.values.contains { $0() } ? 0 : alone + Self.looks
            }
            self?.said = nil
        }
    }
    /// Takes the strip away.
    public func hush() {
        fading?.cancel()
        said = nil
    }
}
