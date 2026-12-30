import PolicyCore
import SwiftUI

/// The rules programs suggested. Each is off until the owner uses it, and gone when they discard it.
struct SuggestedRulesView: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @State private var problem: String?

    var body: some View {
        let rules = screen.suggestions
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
        .alive()
        .navigationTitle(tr("Rules")).navigationSubtitle(RuleSidebarItem.proposed.countText(repository.proposals.count))
    }

    private func row(_ rule: Rule) -> some View {
        let used = screen.wasUsed(rule.id)
        let app = RuleSummary.processName(rule.process)
        return HStack(spacing: 12) {
            AppIcon(path: KnownPrograms.shared.path(of: rule.process) ?? "", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: app).font(.headline)
                Text(verbatim: RuleSummary.describe(rule))
                if let path = rule.process?.path { Text(verbatim: path).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
            }.accessibilityElement(children: .combine).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Discard") {
                decide(tr("Discard Suggestion"), saying: tr("Suggestion discarded")) { try repository.rejectProposal(rule.id) }
            }.opacity(used ? 0 : 1).named(tr("Discard"), for: app)
            Button {
                decide(tr("Use Suggested Rule"), saying: tr("Rule added. You find it under All Rules.")) { try screen.use(suggestion: rule) }
            } label: {
                MorphingText(used ? tr("Added") : tr("Use This Rule"))
            }.motion(.word, value: used).named(used ? tr("Added") : tr("Use This Rule"), for: app)
        }
        .disabled(settingsStore.editingLocked || used)
    }
    private func decide(_ name: String, saying: String, _ change: () throws -> Void) {
        do {
            try history.perform(name, saying: saying, change)
            problem = nil
        } catch { problem = errorText(error) }
    }
}
