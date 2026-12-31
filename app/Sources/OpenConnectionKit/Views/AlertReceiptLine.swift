import PolicyCore
import SwiftUI

/// "Allowed Safari · apple.com · Change": what the last answer did, and the way to change it.
struct AlertReceiptLine: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(SettingsStore.self) private var settingsStore
    let receipt: AlertReceipt
    /// Why the last change of an answer failed. The line stays when the next answer takes this one's place, and the reason must not.
    @State private var failed: (receipt: AlertReceipt, reason: String)?
    private var problem: String? { failed?.receipt == receipt ? failed?.reason : nil }

    var body: some View {
        let action = receipt.action(in: repository)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VerdictGlyph(action: action, size: 14).accessibilityHidden(true)
                MorphingText(action == .allow ? tr("Allowed") : tr("Blocked")).fontWeight(.medium)
                Text(verbatim: receipt.app + " · " + receipt.place).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(Text(verbatim: receipt.place))
                Spacer(minLength: 8)
                if receipt.rule(in: repository) != nil {
                    Menu("Change") {
                        if receipt.canReverse(in: repository) {
                            Button(action == .allow ? tr("Block from Now On") : tr("Allow from Now On")) {
                                change(letsThrough: action == .deny) { try receipt.reverse(in: repository, history: history) }
                            }
                        }
                        Button("Forget This Answer") { change { try receipt.forget(in: repository, history: history) } }
                    }
                    .menuStyle(.button).controlSize(.small).fixedSize().disabled(settingsStore.editingLocked)
                }
            }
            if let problem = problem ?? receipt.unsaved { ProblemText(problem) }
        }
        .font(.callout).motion(.word, value: action).accessibilityElement(children: .contain)
    }
    private func change(letsThrough: Bool = false, _ make: () throws -> Void) {
        failed = letsThrough ? alerts.refusal(of: .current()).map { (receipt, $0) } : nil
        guard failed == nil else { return }
        do {
            try make()
        } catch { failed = (receipt, errorText(error)) }
    }
}

/// Many questions at once wear people out, and then they click anything. This offers to end them, with the choice that Home and the menu bar have.
struct StopAsking: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(QuickControls.self) private var controls
    @State private var problem: String?
    var body: some View {
        if alerts.offersToStopAsking, controls.operationMode == .interactive, controls.canSwitch, controls.canChooseMode {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Too many questions?").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Allow Apps Without a Rule") { stop(.silentAllow) }.help(
                        "Apps you have not decided about connect without a question. Your rules and lists still block.")
                    Button("Block Apps Without a Rule") { stop(.silentDeny) }.help("Apps you have not decided about stay offline until you allow them.")
                }.controlSize(.small)
                if let problem { ProblemText(problem) }
            }
            .font(.callout).transition(.card)
        }
    }
    private func stop(_ mode: OperationMode) {
        problem = mode == .silentAllow ? alerts.refusal(of: .current()) : nil
        guard problem == nil else { return }
        problem = controls.stopAsking(mode, closing: alerts)
    }
}
