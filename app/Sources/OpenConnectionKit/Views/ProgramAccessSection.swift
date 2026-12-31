import PolicyWire
import SwiftUI

/// What programs other than this app may do, for how long, and what they did. The system asks for a fingerprint or a password whenever a
/// change here opens something.
struct ProgramAccessSection: View {
    @Environment(ProgramAccessModel.self) private var access
    @Environment(SettingsStore.self) private var settingsStore

    var body: some View {
        // The access ends by itself, and the page has to notice.
        TimelineView(.everyMinute) { _ in
            CardSection("Other Programs") {
                Note(
                    """
                    Other programs can see the status, your rules and your settings, and they can suggest a rule. Anything more is up to you. Access given \
                    here ends by itself.
                    """)
                terminalSwitch
                CheckBlock(
                    "Scripts",
                    detail: "Lets scripts do more. A script program is recognised by its location, not by its signature.", isOn: scripting
                )
                .disabled(locked)
                if let until = access.until {
                    ValueRow("Ends") {
                        Text(verbatim: until.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        Menu("Change…") {
                            ForEach(ProgramAccessModel.Period.allCases) { period in
                                Button(period.title) { Task { await access.setPeriod(period, reason: tr("give other programs access for longer")) } }
                            }
                        }.fixedSize().disabled(locked)
                    }.transition(.card)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(ProgramAccess.allCases, id: \.self) { item in
                            CheckBlock(item.title, detail: item.detail, isOn: permission(item)).disabled(locked)
                        }
                    }.transition(.card)
                }
                answersSwitch
                if access.confirming {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for your confirmation…").font(.callout).foregroundStyle(.secondary)
                    }.transition(.card)
                }
                DisclosureGroup("What Programs Did", isExpanded: settingsStore.fold("programRecord").moving(.standard)) { ProgramRecord() }
            }
            .motion(.standard, value: access.until != nil).motion(.standard, value: access.confirming)
        }
    }
    private static let commandPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/openconnection").path
    /// With the command's place under it: no search path leads to the command.
    @ViewBuilder private var terminalSwitch: some View {
        CheckBlock("Commands in Terminal", detail: "Lets the openconnection command do more, whichever program starts it.", isOn: terminal).disabled(locked)
        Text(verbatim: Self.commandPath).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(.leading, Theme.Spacing.pt22)
    }
    /// Apart from the access above, which ends by itself.
    private var answersSwitch: some View {
        CheckBlock(
            "Let other programs press Allow",
            detail: """
                For remote control and automation. With this off, only your own click or key, or an accessibility feature of macOS, lets a \
                connection through. This stays on until you turn it off.
                """,
            isOn: answers
        ).disabled(locked)
    }
    private var locked: Bool { !access.isAvailable || access.confirming }
    private var terminal: Binding<Bool> {
        Binding(get: { access.terminalIsOn }, set: { on in Task { await access.setTerminal(on, reason: tr("give other programs access to your firewall")) } })
    }
    private var scripting: Binding<Bool> {
        Binding(get: { access.scriptingIsOn }, set: { on in Task { await access.setScripting(on, reason: tr("give other programs access to your firewall")) } })
    }
    private var answers: Binding<Bool> {
        Binding(get: { access.answersAreOn }, set: { on in Task { await access.setAnswers(on, reason: tr("let other programs press Allow for you")) } })
    }
    private func permission(_ item: ProgramAccess) -> Binding<Bool> {
        Binding(get: { access.isPermitted(item) }, set: { on in Task { await access.permit(item, on, reason: item.reason) } })
    }
}

/// The last things programs did or tried, newest first.
struct ProgramRecord: View {
    @Environment(ProgramAccessModel.self) private var access
    private static let shownEntries = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if access.entries.isEmpty { EmptyRow("Nothing yet. What programs do, or were refused, is written down here.") }
            ForEach(Array(access.entries.prefix(Self.shownEntries).enumerated()), id: \.offset) { _, entry in
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: entry.title)
                        Text(verbatim: entry.detail).font(.callout).foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                } icon: {
                    Image(systemName: Self.symbol(entry)).foregroundStyle(entry.outcome == .done ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.ask))
                        .frame(width: 18)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, Theme.Spacing.pt8)
        .task { await access.refreshEntries() }
    }
    private static func symbol(_ entry: ProgramAccessEntry) -> String {
        if entry.permitted != nil { return "person.badge.key" }
        return switch entry.outcome {
        case .done: "checkmark"
        case .refused: "nosign"
        case .failed: "exclamationmark.triangle"
        }
    }
}
