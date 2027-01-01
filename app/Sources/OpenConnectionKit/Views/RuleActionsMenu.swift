import SwiftUI

/// What can be done to rules. The same entries stand in the row's menu and in the menu button over the list.
struct RuleActionsMenu: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    let actions: RuleActions
    let ids: Set<String>
    let list: [RuleRow]
    private var expired: Bool { actions.item == .suggestion(.expiredTemporary) }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        if expired {
            Button("Make Permanent") { actions.makeExpiredPermanent(Array(ids)) }.disabled(locked)
            Button("Dismiss") { actions.dismiss(ids) }
        } else {
            editing
            if screen.hasUnapproved(ids) { Button("Approve") { actions.approve(ids) } }
            Button("Enable") { actions.setEnabled(true, ids) }.disabled(locked)
            Button("Disable") { actions.setEnabled(false, ids) }.disabled(locked)
            if screen.hasTemporary(ids) { Button("Make Permanent") { actions.makePermanent(Array(ids)) }.disabled(locked) }
            if !actions.item.isBlocklist { places }
        }
        Button("Copy") { copy() }
        if !expired {
            Divider()
            Button("Delete", role: .destructive) { actions.delete(ids) }.disabled(locked)
        }
    }
    /// What only makes sense for one rule.
    @ViewBuilder private var editing: some View {
        if ids.count == 1, let id = ids.first {
            Button("Edit") {
                screen.select(ids, in: actions.item)
                screen.openEditor()
            }
            if screen.hasDraft(id) {
                Button("Save Changes") { actions.save(id) }.disabled(locked)
                Button("Discard Changes") { screen.discardDraft(id) }
            }
            Divider()
        }
    }
    @ViewBuilder private var places: some View {
        Menu("Move to Group") {
            Button("No group") { actions.move(ids, toGroup: nil) }
            ForEach(repository.groupsTakingRules(), id: \.id) { group in
                Button(repository.groupName(group.id)) { actions.move(ids, toGroup: group.id) }
            }
        }.disabled(locked)
        Menu("Add to Profile") {
            Button("Every profile") { actions.add(ids, toProfile: nil) }
            ForEach(repository.shownProfiles, id: \.id) { profile in Button(profile.name) { actions.add(ids, toProfile: profile.id) } }
        }.disabled(locked)
    }
    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(screen.carriedText(ids, list: list), forType: .string)
        history.say(tr("Copied"))
    }
}
