import PolicyCore
import SwiftUI

/// The rules programs suggested. Each is off until the owner uses it, and gone when they discard it.
struct SuggestedRulesView: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @State private var problem: String?

    var body: some View {
        let rules = repository.proposals
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let problem { ProblemText(problem) }
                if rules.isEmpty {
                    ContentUnavailableView {
                        Label("No suggestions", systemImage: RuleSidebarItem.proposed.symbol)
                    } description: {
                        Text("When a program suggests a rule, it waits here for you.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    Text("Programs suggested these rules. They do nothing until you use them.").font(.title3).foregroundStyle(.secondary)
                    CardSection { ForEach(rules, id: \.id) { row($0).transition(.card) } }
                    Note("Go by the location of the program. Its name and its maker are only what the suggestion says.")
                }
            }
            .motion(.standard, value: rules.map(\.id)).motion(.standard, value: problem)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationTitle(tr("Rules")).navigationSubtitle(RuleSidebarItem.proposed.countText(rules.count))
    }

    private func row(_ rule: Rule) -> some View {
        HStack(spacing: 12) {
            AppIcon(path: rule.process?.path ?? "", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: RuleSummary.processName(rule.process)).font(.headline)
                Text(verbatim: RuleSummary.describe(rule))
                if let path = rule.process?.path { Text(verbatim: path).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Discard") { decide { try repository.rejectProposal(rule.id) } }
            Button("Use This Rule") { decide { try repository.approveProposal(rule.id) } }
        }
        .disabled(settingsStore.editingLocked)
    }
    private func decide(_ change: () throws -> Void) {
        do {
            try change()
            problem = nil
        } catch { problem = errorText(error) }
    }
}
