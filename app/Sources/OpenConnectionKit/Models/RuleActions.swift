import Foundation
import PolicyCore

/// What the Rules page does to the rules a person picked: each change as one step that can be taken back, with what the page says about it.
/// The list, its menus, the inspector and the chips all act through this, so that they do the same.
@MainActor struct RuleActions {
    let screen: RulesScreenModel
    let repository: RuleRepository
    let history: ChangeHistory
    let item: RuleSidebarItem
    /// Says why something did not work.
    let report: (String) -> Void
    /// More rules than can be brought back: the page asks first.
    let ask: (Set<String>) -> Void
    /// Goes to another list.
    let showScope: (RuleSidebarItem) -> Void

    private func apply(_ work: () throws -> Void) { do { try work() } catch { report(errorText(error)) } }
    func perform(_ name: String, saying: String? = nil, _ work: () throws -> Void) {
        apply { try history.perform(name, saying: saying, work) }
    }
    /// Says how many rules the work changed: what was picked may hold rules that were like that already.
    private func tell(_ name: String, _ saying: (Int) -> String, of work: () throws -> Int) {
        apply { try history.perform(name, telling: saying, work) }
    }
    func delete(_ ids: Set<String>, asked: Bool = false) {
        guard !ids.isEmpty else { return }
        // The rule ended by itself. Only its line in the list goes.
        if item == .suggestion(.expiredTemporary) { return dismiss(ids) }
        if ids.count > ChangeHistory.largest && !asked { return ask(ids) }
        perform(
            ids.count == 1 ? tr("Delete Rule") : tr("Delete Rules"), saying: ids.count == 1 ? tr("Rule deleted") : tr("%lld rules deleted", count: ids.count)
        ) { try screen.remove(ids, from: item) }
    }
    func dismiss(_ ids: Set<String>) {
        perform(tr("Dismiss Rules"), saying: tr("%lld rules dismissed", count: ids.count)) { try screen.remove(ids, from: item) }
    }
    func approve(_ ids: Set<String>) {
        let new = ids.filter { !repository.metadata(for: $0).approved }
        guard !new.isEmpty else { return }
        apply {
            try repository.guardService()
            repository.approve(ruleIDs: Array(new))
            history.say(tr("%lld rules approved", count: new.count))
        }
    }
    func approveAndNext(_ selection: Set<String>, _ list: [RuleRow]) {
        apply {
            try repository.guardService()
            guard let next = screen.approveAndNext(selection: selection, visible: list) else { return }
            screen.select(next, in: item)
            screen.scrollTarget = next.first
        }
    }
    func setEnabled(_ on: Bool, _ ids: Set<String>) {
        // Switched off, a rule leaves the list of active ones.
        let leaves = ids.count > 1 || (!on && item == .active)
        let changing = repository.rules.rules(withIDs: ids).count { ($0.enabled != false) != on }
        perform(
            on ? tr("Turn On Rule") : tr("Turn Off Rule"),
            saying: leaves ? (on ? tr("%lld rules turned on", count: changing) : tr("%lld rules turned off", count: changing)) : nil
        ) { try screen.setEnabled(on, rules: Array(ids)) }
    }
    /// What Space does to the selected rows. Off only when all of them are on, as a checkbox over several does.
    func switchOver(_ ids: Set<String>, in list: [RuleRow]) {
        let on = list.contains { ids.contains($0.id) && $0.rule.enabled == false }
        setEnabled(on, ids)
        // VoiceOver does not read a row again that changes under it, and one rule that stays in the list shows nothing in the strip.
        guard ids.count == 1, history.said == nil, let rule = ids.first.flatMap(repository.rule), (rule.enabled != false) == on else { return }
        history.speak(on ? tr("On") : tr("Off"))
    }
    func makePermanent(_ ids: [String]) {
        if item == .suggestion(.expiredTemporary) { return makeExpiredPermanent(ids) }
        let changing = repository.rules.rules(withIDs: Set(ids)).count { ($0.lifetime?.kind ?? .forever) != .forever }
        perform(tr("Make Permanent"), saying: tr("%lld rules made permanent", count: changing)) { try screen.makeSuggestedPermanent(ids) }
    }
    /// The same for rules that ran out already.
    func makeExpiredPermanent(_ ids: [String]) {
        let known = Set(repository.profiles.map(\.id))
        let rules = repository.expiredTemporary.filter { ids.contains($0.id) }
        let withoutProfile = rules.filter { $0.profileID.map(known.contains) == false }
        let withoutGroup = rules.count { repository.hasLostGroup($0) && !withoutProfile.contains($0) }
        var said = [tr("%lld rules made permanent", count: ids.count)]
        if !withoutProfile.isEmpty { said.append(tr("Switched off, because their profile no longer exists: %lld.", withoutProfile.count)) }
        if withoutGroup > 0 { said.append(tr("Switched off, because their rule group no longer exists: %lld.", withoutGroup)) }
        let text = said.count == 1 ? said[0] : said[0] + ". " + said.dropFirst().joined(separator: " ")
        perform(tr("Make Permanent"), saying: text) { try screen.makeExpiredPermanent(ids) }
    }
    func move(_ ids: Set<String>, toGroup group: String?) {
        let name = group.map(repository.groupName)
        tell(tr("Move to Group")) { count in
            name.map { tr("%lld rules moved to %@", count: count, $0) } ?? tr("%lld rules taken out of their group", count: count)
        } of: {
            try screen.move(Array(ids), toGroup: group)
        }
    }
    func add(_ ids: Set<String>, toProfile profile: String?) {
        let name = profile.flatMap { id in repository.profiles.first { $0.id == id }?.name }
        tell(tr("Add to Profile")) { count in
            name.map { tr("%lld rules added to %@", count: count, $0) } ?? tr("%lld rules now apply in every profile", count: count)
        } of: {
            try screen.add(Array(ids), toProfile: profile)
        }
    }
    func save(_ id: String) {
        guard let rule = repository.rule(id) else { return }
        perform(tr("Change Rule")) { try screen.save(screen.draft(for: rule), isNew: false) }
        reveal(id)
    }
    /// Shows a rule that was made or changed, wherever it went.
    func reveal(_ id: String) {
        switch screen.reveal(id, in: item) {
        case .shown: break
        case .cleared: history.say(tr("Search and filters cleared to show the rule"))
        case .elsewhere:
            // A rule that is gone was not saved.
            guard repository.rule(id) != nil, screen.reveal(id, in: .all) != .elsewhere else { return }
            showScope(.all)
            history.say(tr("The rule is now under All Rules"))
        }
    }
    func setGroup(_ id: String, on: Bool) {
        perform(on ? tr("Turn On Group") : tr("Turn Off Group")) {
            try repository.setGroupEnabled(on, groupID: id)
        }
    }
    /// What is dropped on a blocklist the person keeps joins it. What the list already has stays as it is.
    func addSites(_ items: [Carried], toBlocklist id: String) {
        apply {
            let data = try BlocklistChanges.data(from: items)
            guard !data.isEmpty else { return }
            let (added, rejected) = try history.perform(tr("Add to This List")) { try repository.addEntries(of: data, to: id) }
            history.say(ImportNotice.added(added, rejected: rejected), offersUndo: added > 0 && history.undoName == tr("Add to This List"))
        }
    }
}

extension ChangeHistory {
    /// An import of rules as one step that can be taken back, said with what else there is to know about the file.
    @discardableResult func performImport<Result>(_ change: ((RuleRepository.ImportedRules) -> Void) throws -> Result) rethrows -> Result {
        let before = said?.id
        var brought = RuleRepository.ImportedRules()
        let nothing = tr("Nothing new was imported.")
        var imported: String { brought.count == 0 ? nothing : tr("%lld rules imported", count: brought.count) }
        let result = try perform(tr("Import Rules"), telling: { _ in imported }, { try change { brought = $0 } })
        // Only a strip of this step may offer its Undo: a file that changed nothing leaves the strip of the step before.
        let isStep = said?.id != before
        if !brought.notes.isEmpty {
            let first = brought.count == 0 ? nothing : imported + "."
            say(([first] + brought.notes).joined(separator: " "), offersUndo: isStep && said?.offersUndo == true)
        } else if !isStep {
            say(nothing)
        }
        return result
    }
}
