import SwiftUI
import PolicyCore

/// The column beside the list: the selected rule, the selected rules, or with nothing selected the list itself.
struct RulesInspector: View {
    @Environment(RuleRepository.self) private var repository
    let actions: RuleActions
    let selection: Set<String>
    @Binding var error: String?
    let importing: () -> Void
    private var item: RuleSidebarItem { actions.item }

    var body: some View {
        if case .suggestion(.expiredTemporary) = item, selection.count == 1, let id = selection.first,
            let rule = repository.expiredTemporary.first(where: { $0.id == id })
        {
            ExpiredRuleInspector(rule: rule)
        } else if selection.count == 1, let id = selection.first, let rule = repository.rule(id) {
            RuleEditorView(
                now: repository.now, rule: rule, style: .inspector,
                onDone: { id in if let id { actions.reveal(id) } }
            ).id(rule.id)
        } else if selection.count > 1 {
            SeveralRulesInspector(actions: actions, selection: selection)
        } else {
            nothingSelected
        }
    }
    @ViewBuilder private var nothingSelected: some View {
        switch item {
        case .group(let id): GroupInspector(groupID: id, error: $error).id(id)
        case .blocklist(let id): BlocklistInspector(groupID: id, error: $error, importing: importing).id(id)
        case .profile(let id?): ProfileInspector(profileID: id, error: $error).id(id)
        default:
            InfoPanel(
                text: item.explanation + " "
                    + tr("Select a rule to edit it. A rule is active when it is enabled, its group and profile are active, and the network filter is on."))
        }
    }
}

private struct ExpiredRuleInspector: View {
    let rule: Rule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Expired").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "hourglass.bottomhalf.filled").foregroundStyle(.secondary)
            }
            Text(verbatim: RuleSummary.processName(rule.process) + ": " + RuleSummary.describe(rule)).textSelection(.enabled)
            if let d = rule.lifetime?.deadline {
                Text("Ran out \(d.formatted(date: .abbreviated, time: .shortened)).").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SeveralRulesInspector: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(SettingsStore.self) private var settingsStore
    let actions: RuleActions
    let selection: Set<String>
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("\(selection.count) rules selected").font(.title3.weight(.semibold)).contentTransition(.numericText()).accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "checklist")
            }
            // A rule that ran out is not on or off any more.
            if actions.item != .suggestion(.expiredTemporary) {
                button("Enable", symbol: "checkmark.square") { actions.setEnabled(true, selection) }.disabled(locked)
                button("Disable", symbol: "square") { actions.setEnabled(false, selection) }.disabled(locked)
                button("Approve", symbol: "checkmark.seal") { actions.approve(selection) }.disabled(!screen.hasUnapproved(selection))
            }
            button("Make Permanent", symbol: "infinity") { actions.makePermanent(Array(selection)) }
                .disabled(locked || actions.item != .suggestion(.expiredTemporary) && !screen.hasTemporary(selection))
            button("Delete", symbol: "trash", role: .destructive) { actions.delete(selection) }.disabled(locked)
            Spacer()
        }.padding(Theme.Spacing.pt16).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func button(_ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, _ action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) { Label(title, systemImage: symbol) }
    }
}
