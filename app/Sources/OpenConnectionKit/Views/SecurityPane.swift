import SwiftUI
import PolicyCore
import PolicyWire

struct SecurityPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.security, locked: false) {
            VStack(alignment: .leading, spacing: 22) {
                if !mirror.isRemote {
                    Banner(
                        text:
                            "These settings are enforced by the background service. While it is not connected, only the rule, profile and settings "
                            + "locks in this app apply.")
                }
                if let m = mirror.syncMessage { Banner(text: m).spoken(tr(m)) }
                CardSection("Editing") {
                    CheckBlock(
                        "Allow rule editing",
                        detail: """
                            With this off, rules, groups and blocklists cannot be created, changed or deleted in this app. Answers to questions still count.
                            """,
                        isOn: $store.settings.security.allowRuleEditing)
                    CheckBlock(
                        "Allow profile switching", detail: "With this off, the menu bar and profile controls cannot change the active profile.",
                        isOn: $store.settings.security.allowProfileSwitching)
                    CheckBlock(
                        "Allow settings editing", detail: "With this off, the other settings panes are read-only here.",
                        isOn: $store.settings.security.allowSettingsEditing)
                    CheckBlock(
                        "Allow global rule editing",
                        detail:
                            "Rules that apply to every user, groups, online lists and whole-configuration imports need an administrator unless "
                            + "this is on. Without it, a standard user may change only their own rules that belong to no group.",
                        isOn: $store.settings.security.allowGlobalRuleEditing)
                }
                ProgramAccessSection()
                UndecidedSection()
                CardSection("Privacy and Verification") {
                    CheckBlock(
                        "Hide my connections from other users", detail: "Even an administrator then sees only their own connections on the Map.",
                        isOn: $store.settings.security.hideConnectionsFromOtherUsers)
                    VStack(alignment: .leading, spacing: 8) {
                        CheckBlock("Verify the filter against the service's decisions", isOn: $store.settings.security.filterVerification)
                        FilterVerificationSection().padding(.leading, Theme.Spacing.pt22)
                    }
                }
                CardSection("Remembered App Signatures") { CodeRequirementsSection() }
            }
        }
    }
}

/// What happens to a connection while the service cannot be asked.
private struct UndecidedSection: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        CardSection("If OpenConnection Cannot Decide", help: .withoutDecision) {
            VStack(alignment: .leading, spacing: 4) {
                ValueRow("Then") {
                    Picker("Then", selection: $store.settings.general.filterFailMode) {
                        Text("Allow the connection").tag(FilterFailMode.allow)
                        Text("Block only when overloaded").tag(FilterFailMode.denyOnOverload)
                        Text("Block the connection").tag(FilterFailMode.denyAll)
                    }.labelsHidden().fixedSize().accessibilityLabel("If OpenConnection Cannot Decide")
                }
                Text(verbatim: SettingsText.failModeDetail(store.settings.general.filterFailMode)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Block mode and Block Everything stay in force either way.").font(.callout).foregroundStyle(.secondary)
                ValueRow("If the saved state is damaged") {
                    // Unanswered means allow, the default; the launch question sets the answer.
                    Picker(
                        "If the saved state is damaged",
                        selection: Binding(
                            get: { store.settings.general.filterDamagedStateDefault ?? .allow },
                            set: { store.settings.general.filterDamagedStateDefault = $0 })
                    ) {
                        Text("Let connections pass").tag(FilterDamagedDefault.allow)
                        Text("Block until protection runs").tag(FilterDamagedDefault.block)
                    }.labelsHidden().fixedSize()
                }
                Text(
                    """
                    OpenConnection remembers between restarts whether everything was blocked. If that note is damaged, this applies for the \
                    moment until protection runs.
                    """
                ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FilterVerificationSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let v = mirror.status.filterVerification {
                LabeledContent("Reports checked", value: "\(v.reportsChecked)")
                LabeledContent("Mismatches", value: "\(v.mismatchCount)")
                if let a = v.availability {
                    LabeledContent("Connections without a decision", value: "\(a.withoutDecision)")
                    LabeledContent("At a full queue (overload)", value: "\(a.overloaded)")
                    LabeledContent("Blocked without a decision", value: "\(a.denied)")
                }
                if v.mismatchCount > 0 {
                    Banner(
                        text:
                            """
                            The filter and the background service did not agree on some connections. Nothing stops working, but it is worth a \
                            look.
                            """
                    )
                }
                ForEach(Array(v.recent.enumerated()), id: \.offset) { _, m in
                    Text(verbatim: SettingsText.filterMismatchLine(m)).font(.caption).foregroundStyle(.secondary)
                }
                if !v.enabled { Text("Checking is off.").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text(mirror.isRemote ? "No verification report yet." : "Available when the background service is connected.").font(.caption).foregroundStyle(
                    .secondary)
            }
        }.labeledContentStyle(.valueAtTheEnd)
    }
}

struct CodeRequirementsSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var removing: CodeRequirementRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !mirror.isRemote {
                Note(
                    """
                    The background service remembers the signature of an app when you answer a question about it, unless the answer \
                    counts only once. Connect it to see the list.
                    """)
            } else {
                if mirror.status.codeRequirements.isEmpty { Note("No app has been remembered yet.") }
                ForEach(mirror.status.codeRequirements, id: \.key) { r in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(AppName.file(r.path)).font(.body.bold())
                            Text(r.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text(verbatim: SettingsText.signatureLine(r)).font(.caption)
                            Text(verbatim: tr("Remembered %@", r.updatedAt.formatted(date: .abbreviated, time: .shortened))).font(.caption2).foregroundStyle(
                                .secondary)
                        }.accessibilityElement(children: .combine)
                        Spacer()
                        Button("Remove…", role: .destructive) { removing = r }.named(tr("Remove"), for: AppName.file(r.path))
                    }
                }
                HStack {
                    Button("Refresh") { Task { await mirror.refreshCodeRequirements() } }
                    Spacer()
                }
                Note(
                    """
                    Removing one stops the check for that app until you next answer a question about it. A rule you make \
                    yourself does not bring it back.
                    """)
            }
        }
        .confirmationDialog(
            "Remove the remembered signature?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let r = removing { Task { await mirror.removeCodeRequirement(key: r.key) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text(removing.map { AppName.file($0.path) } ?? "")
        }
    }
}
