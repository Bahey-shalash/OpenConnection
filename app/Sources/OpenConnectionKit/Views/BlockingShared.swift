import SwiftUI
import PolicyCore

/// What the cards of the Blocking page share: the rows to light up, and what went wrong.
@MainActor @Observable final class BlockingPageState {
    /// The rows that were just put where they are: they light up for a moment and scroll into view.
    var lit: Set<String> = []
    var problem: String?
    func show(_ rows: [String]) { Motion.run(.lively) { lit = Set(rows) } }
}

/// The changes a card of the Blocking page makes. Each can be taken back.
@MainActor struct BlockingChanges: DynamicProperty {
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    let page: BlockingPageState

    @discardableResult func act(_ name: String, saying text: String? = nil, _ change: () throws -> Void) -> Bool {
        act(name, telling: { text }, change)
    }
    private func act(_ name: String, telling text: () -> String?, _ change: () throws -> Void) -> Bool {
        do {
            try history.perform(name, telling: { _ in text() }, change)
            return true
        } catch {
            page.problem = errorText(error)
            return false
        }
    }
    /// Blocks for every app the sites that are not blocked yet, and shows where the sites are.
    @discardableResult func block(_ names: [String]) -> Bool {
        let new = repository.leftToBlock(names)
        guard !new.isEmpty else {
            showBlocked(names)
            return false
        }
        var added: [String] = []
        let blocked = new.count == 1 ? tr("%@ is blocked for every app", new[0]) : tr("%lld sites blocked", count: new.count)
        let saying = repository.saying(blocked, blocking: new)
        let done = act(tr("Block Site"), telling: { repository.told(saying, blocked: new) }) { added = try repository.blockInstead(new) }
        if done { showBlocked(added.isEmpty ? new : added) }
        return done
    }
    func showBlocked(_ names: [String]) { page.show(names.compactMap(repository.blockedSite).map { "blocked:" + $0 }) }
    /// Sites moved to "Allowed Anyway".
    func allowInstead(_ names: [String]) {
        var result: (allowed: [String], addresses: [String]) = ([], [])
        // Addresses, and sites that are allowed already, stay as they are.
        func saying() -> String { result.allowed.count == 1 ? tr("%@ allowed", result.allowed[0]) : tr("%lld sites allowed", count: result.allowed.count) }
        guard act(tr("Allow Site"), telling: saying, { result = try repository.allowInstead(names) }) else { return }
        showAllowed(names)
        if !result.addresses.isEmpty { page.problem = tr("A list cannot leave out an address: %@", result.addresses.joined(separator: ", ")) }
    }
    func showAllowed(_ names: [String]) { page.show(repository.allowedSites.filter { names.contains($0.name) }.map { "allowed:" + $0.id }) }
}

/// The site rows of the two cards from top to bottom, as the arrow keys walk them.
@MainActor enum SiteRows {
    static func keys(_ repository: RuleRepository) -> [String] {
        repository.myBlockedRules.map { "blocked:" + ($0.destination?.value ?? "") } + repository.allowedSites.map { "allowed:" + $0.id }
    }
    /// Why an entry of "Sites You Blocked" does not block now: on the Rules page it can be switched off, alone or with its list, and its site can be
    /// allowed anyway. nil while it blocks.
    static func whyNotBlocked(_ entry: Rule, in repository: RuleRepository) -> String? {
        guard let list = repository.ownBlocklist else { return nil }
        if entry.enabled == false || !list.enabled { return tr("Switched off, so it is not blocked") }
        guard !repository.group(list.id, appliesIn: repository.activeProfileID) else {
            return allowance(over: entry, in: list, repository).map { tr("Gets through, because “%@” is under Allowed Anyway", $0) }
        }
        let profile = repository.profiles.first { $0.id == repository.activeProfileID }
        return tr("Not blocked while the profile “%@” is on", profile?.name ?? "")
    }
    /// The name in "Allowed Anyway" that lets the site of this entry through now: its own, or one above it with everything under it.
    private static func allowance(over entry: Rule, in list: RuleGroup, _ repository: RuleRepository) -> String? {
        guard let value = entry.destination?.value, let name = HostnameNormalizer.aceName(value, trailingDot: .stripOne) else { return nil }
        return list.exceptions?.first {
            !$0.hasExpired(at: repository.now) && $0.holds(inProfile: repository.activeProfileID)
                && ($0.name == name || $0.includesSubdomains == true && name.hasSuffix("." + $0.name))
        }?.name
    }
    static func step(from row: String?, down: Bool, in repository: RuleRepository) -> String? {
        let all = keys(repository)
        guard let row, let i = all.firstIndex(of: row) else { return row }
        return all[min(max(i + (down ? 1 : -1), 0), all.count - 1)]
    }
    /// The row that takes the focus when `row` goes: the next one, or the one before.
    static func neighbour(of row: String, focused: String?, in repository: RuleRepository) -> String? {
        let all = keys(repository)
        guard focused != nil, let i = all.firstIndex(of: row) else { return nil }
        return i + 1 < all.count ? all[i + 1] : i > 0 ? all[i - 1] : nil
    }
}

/// "Nothing was blocked", once that is known.
struct NothingBlockedRow: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var body: some View {
        if let problem = monitor.feed.statisticsProblem {
            ProblemText(problem)
        } else {
            EmptyRow(monitor.feed.hasData ? "Nothing was blocked in the last 24 hours." : "Waiting for the first numbers…")
        }
    }
}

extension View {
    /// The light behind a row that was just put there.
    func highlighted(_ on: Bool) -> some View {
        background {
            RoundedRectangle(cornerRadius: Theme.Radius.pt6).fill(Color.accentColor.opacity(on ? 0.18 : 0))
                .padding(.horizontal, -Theme.Spacing.pt6).padding(.vertical, -Theme.Spacing.pt3)
        }
    }
    /// A row that names a site: it can be picked with a click or the keyboard, dragged, copied and removed with Delete.
    func siteRow(
        _ key: String, mark: RowMark, focus: FocusState<String?>.Binding, lit: Bool, name: String, delete: (() -> Void)?, move: @escaping (Bool) -> Void
    ) -> some View {
        highlighted(lit || focus.wrappedValue == key)
            .contentShape(Rectangle())
            .focusable().focused(focus, equals: key).focusEffectDisabled()
            .onTapGesture { focus.wrappedValue = key }
            .onMoveCommand { direction in if direction == .up || direction == .down { move(direction == .down) } }
            .onDeleteCommand(perform: delete)
            .onCopyCommand { [NSItemProvider(object: name as NSString)] }
            .spokenGroup(name)
            .carries(.site(name), from: mark)
    }
}
