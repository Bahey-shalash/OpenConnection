import SwiftUI
import AppKit
import PolicyCore

/// Where the editor is shown. The inspector edits an existing rule; the sheet creates a new one and keeps the rarely used fields folded.
enum RuleEditorStyle { case inspector, sheet }

/// Who a rule applies to, from its `userID`.
enum RuleOwnerInfo {
    static func title(_ id: UInt32?) -> String {
        guard let id else { return tr("Anyone") }
        if id == 0 { return tr("System") }
        if id == getuid() { return tr("Me") }
        return tr("User") + " \(id)"
    }
    static func symbol(_ id: UInt32?) -> String {
        guard let id else { return "person.2" }
        if id == 0 { return "gearshape" }
        return id == getuid() ? "person" : "person.crop.circle"
    }
}

/// Icon of a process: the real file icon when the path exists, a generic symbol otherwise.
struct RuleProcessIcon: View {
    let pattern: IdentityPattern?
    var size: CGFloat = 24
    var body: some View {
        if let path = pattern?.path, FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: size, height: size).accessibilityHidden(true)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.8)).foregroundStyle(.secondary).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
    private var symbol: String {
        guard let pattern else { return "app.dashed" }
        if let path = pattern.path { return path.hasSuffix(".app") ? "app" : "terminal" }
        if pattern.requireTrustedSignature == true && pattern.codeIdentifier == nil { return "checkmark.shield" }
        return "app"
    }
}

/// Right-aligned "Label: value" lines, as in the inspector's detail block.
struct RuleFactsGrid: View {
    let facts: [(String, String)]
    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                GridRow {
                    Text(verbatim: fact.0 + ":").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(verbatim: fact.1).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.callout)
    }
}

/// Editor for every `Rule` field. Saves only a rule that PolicyCore accepts.
struct RuleEditorView: View {
    @Bindable var store: RuleStore
    @State var draft: RuleDraft
    @State private var original: RuleDraft
    let isNew: Bool
    let style: RuleEditorStyle
    var onDone: (() -> Void)?
    @State private var error: String?
    @State private var showRestrictions: Bool
    @State private var showOptions: Bool

    init(store: RuleStore, rule: Rule?, group: String? = nil, profile: String? = nil, style: RuleEditorStyle = .inspector, onDone: (() -> Void)? = nil) {
        self.store = store
        self.onDone = onDone
        self.style = style
        let start: RuleDraft
        if let rule {
            start = RuleDraft(rule: rule, now: store.now)
            isNew = false
        } else {
            var d = RuleDraft(now: store.now)
            d.groupID = group
            d.profileID = profile
            start = d
            isNew = true
        }
        _draft = State(initialValue: start)
        _original = State(initialValue: start)
        _showRestrictions = State(initialValue: start.transport != nil || !start.ports.isEmpty || !start.customProtocolNumber.isEmpty)
        _showOptions = State(initialValue: style == .inspector)
    }
    private var issues: [ValidationIssue] { draft.validate(now: store.now) }
    private var locked: Bool { store.editingLocked }
    private var changed: Bool { isNew || draft != original }
    /// New rules offer the vendor's menu lifetimes plus a date. A rule that already has Until Login still shows it.
    private var lifetimeKinds: [LifetimeKind] { RuleDraft.offeredLifetimeKinds(current: draft.lifetimeKind) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { header }
                Section("Process") {
                    IdentityEditor(label: "Application", draft: $draft.process, options: [.any, .path, .codeID, .teamAndCodeID, .trustedSignature])
                    IdentityEditor(label: "Via", draft: $draft.via, options: [.any, .path, .codeID, .teamAndCodeID])
                    Text("Via restricts the rule to connections made through a helper process, such as a shell or runtime that launched the application.").font(
                        .caption
                    ).foregroundStyle(.secondary)
                    Toggle("Only for one user", isOn: $draft.restrictToUser)
                    if draft.restrictToUser { Stepper("User ID \(draft.userID)", value: $draft.userID, in: 0...100_000) }
                }
                Section("Action") {
                    Picker("Verdict", selection: $draft.action) {
                        ForEach([Action.allow, .deny, .ask], id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Direction", selection: $draft.direction) {
                        Text("Any").tag(Direction?.none)
                        Text("Outgoing").tag(Direction?.some(.outgoing))
                        Text("Incoming").tag(Direction?.some(.incoming))
                    }
                    Picker("Remote", selection: $draft.destinationKind) { ForEach(DestinationKind.editable, id: \.self) { Text($0.title).tag($0) } }
                    if draft.needsDestinationText {
                        TextField("Comma-separated values", text: $draft.destinationText, axis: .vertical).lineLimit(1...4)
                    }
                    DisclosureGroup("Port and protocol restrictions", isExpanded: $showRestrictions) {
                        TextField("Ports (443, 8000-8100) — empty for any", text: $draft.ports)
                        Picker("Protocol", selection: $draft.transport) {
                            Text("Any").tag(Transport?.none)
                            Text("TCP").tag(Transport?.some(.tcp))
                            Text("UDP").tag(Transport?.some(.udp))
                            Text("ICMP").tag(Transport?.some(.icmp))
                        }
                        TextField("IP protocol number (0-255), optional", text: $draft.customProtocolNumber)
                    }
                }
                Section {
                    DisclosureGroup("More options", isExpanded: $showOptions) {
                        Toggle("Enabled", isOn: $draft.enabled)
                        Toggle("Hide matching connections in the monitor", isOn: $draft.hideFromMonitor)
                        Toggle("Show a notification", isOn: $draft.notify)
                        Toggle("Play a sound", isOn: $draft.playSound)
                        Picker("Priority", selection: Binding(get: { draft.priorityLevel }, set: { draft.priorityLevel = $0 })) {
                            ForEach(PriorityLevel.allCases) { Text($0.title).tag($0) }
                        }
                        Text("Higher priority overrides lower priority regardless of how specific a rule is. Use it to override a blocklist entry.").font(
                            .caption
                        ).foregroundStyle(.secondary)
                        Picker("Lifetime", selection: $draft.lifetimeKind) {
                            ForEach(lifetimeKinds, id: \.self) { Text($0.title).tag($0) }
                        }
                        if draft.lifetimeKind == .untilDate { DatePicker("Expires", selection: $draft.deadline) }
                        if [.untilProcessExit, .untilLogout, .untilRestart, .untilLogin].contains(draft.lifetimeKind) {
                            TextField(
                                draft.lifetimeKind == .untilProcessExit
                                    ? "Process instance identifier"
                                    : (draft.lifetimeKind == .untilLogout || draft.lifetimeKind == .untilLogin)
                                        ? "Login session identifier" : "Boot identifier", text: $draft.lifetimeToken)
                        }
                        Picker("Profile", selection: $draft.profileID) {
                            Text("Effective in all profiles").tag(String?.none)
                            ForEach(store.profiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                        }
                        Picker("Group", selection: $draft.groupID) {
                            Text("No group").tag(String?.none)
                            ForEach(store.ruleGroups, id: \.id) { Text(store.groupName($0.id)).tag(String?.some($0.id)) }
                        }
                        Toggle("Require a local identity baseline", isOn: $draft.requiresLocalIdentityBaseline)
                    }
                }
                Section("Notes") { TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(2...6) }
                if !issues.isEmpty {
                    Section("Check") {
                        ForEach(issues) { i in
                            Label("\(i.field): \(i.message)", systemImage: i.severity == .error ? "xmark.octagon" : "exclamationmark.triangle").foregroundStyle(
                                i.severity == .error ? .red : .orange
                            ).font(.callout)
                        }
                    }
                }
            }.formStyle(.grouped).disabled(locked)
            Divider()
            HStack {
                if let error { Text(error).foregroundStyle(.red).font(.caption).lineLimit(2) }
                Spacer()
                Button(isNew ? "Cancel" : "Revert") { revert() }.keyboardShortcut(isNew ? .cancelAction : nil).disabled(!isNew && !changed)
                Button(isNew ? "Create Rule" : "Save") { save() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                    draft.hasErrors || locked || !changed)
            }.padding(10)
        }
    }

    // MARK: header (process, verdict sentence, state notices, facts)
    @ViewBuilder private var header: some View {
        let pattern = draft.process.pattern()
        VStack(alignment: .leading, spacing: 10) {
            if locked {
                EditorNotice(
                    symbol: "lock.fill", tint: .secondary, title: tr("Locked"),
                    text: tr("Rule editing is turned off in Security settings. Fields are read-only."))
            }
            HStack(spacing: 10) {
                RuleProcessIcon(pattern: pattern, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: RuleSummary.processName(pattern)).font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: isNew ? tr("New Rule") : (pattern?.path ?? pattern?.codeIdentifier ?? "")).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if style == .inspector && !isNew && !draft.enabled { PillBadge(text: tr("Disabled")) }
            }
            Text(verbatim: sentence).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(10).background(draft.action.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8)).textSelection(.enabled)
            if !isNew {
                stateNotices
                RuleFactsGrid(facts: facts)
            }
        }
    }
    @ViewBuilder private var stateNotices: some View {
        let meta = store.metadata(for: draft.id)
        if !meta.approved {
            EditorNotice(
                symbol: "circle.fill", tint: .blue, title: tr("Unapproved"), text: tr("This rule is waiting for your review."), buttonTitle: tr("Approve")
            ) { store.approve(ruleIDs: [draft.id]) }
        }
        if let rule = store.rule(draft.id), !store.isActive(rule) {
            EditorNotice(symbol: "moon.zzz", tint: .secondary, title: tr("Inactive"), text: inactiveReasons(rule))
        }
    }
    private var facts: [(String, String)] {
        let meta = store.metadata(for: draft.id)
        var out: [(String, String)] = []
        if let path = draft.process.pattern()?.path { out.append((tr("Path"), path)) }
        out.append((tr("Identification"), draft.process.mode.title))
        out.append((tr("Priority"), draft.priorityLevel.title))
        out.append((tr("Owner"), RuleOwnerInfo.title(draft.restrictToUser ? draft.userID : nil)))
        if meta.createdAt != .distantPast {
            out.append((tr("Created"), meta.createdAt.formatted(date: .abbreviated, time: .shortened)))
            out.append((tr("Modified"), meta.modifiedAt.formatted(date: .abbreviated, time: .shortened)))
        }
        out.append((tr("Used"), meta.useCount > 0 ? "\(meta.useCount)×" : tr("never")))
        if let used = meta.lastUsedAt { out.append((tr("Last"), used.formatted(date: .abbreviated, time: .shortened))) }
        return out
    }
    private var sentence: String {
        guard let rule = try? draft.makeRule() else { return "Complete the highlighted fields to see a summary." }
        let text = RuleSummary.describe(rule)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    private func inactiveReasons(_ rule: Rule) -> String { InactiveRuleReasons.sentence(for: rule, in: store) }

    private func revert() {
        if isNew {
            onDone?()
        } else if let r = store.rule(draft.id) {
            draft = RuleDraft(rule: r, now: store.now)
            original = draft
            error = nil
        }
    }
    private func save() {
        do {
            let rule = try draft.makeRule()
            if isNew { try store.add(rule) } else { try store.update(rule) }
            original = draft
            error = nil
            onDone?()
        } catch { self.error = String(describing: error) }
    }
}

/// Tinted card with a title, a sentence and an optional button ("Unapproved ... Approve").
private struct EditorNotice: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String
    var buttonTitle: String?
    var action: (() -> Void)?
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.callout.weight(.semibold))
                Text(verbatim: text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if let buttonTitle, let action { Button(buttonTitle, action: action).controlSize(.small) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct IdentityEditor: View {
    let label: String
    @Binding var draft: RuleDraft.IdentityDraft
    let options: [IdentificationMode]
    var body: some View {
        Picker(label, selection: $draft.mode) { ForEach(options) { Text($0.title).tag($0) } }
        switch draft.mode {
        case .path: TextField("Executable path", text: $draft.path)
        case .codeID: TextField("Code identifier (for example com.example.app)", text: $draft.codeIdentifier)
        case .teamAndCodeID:
            TextField("Developer team", text: $draft.teamIdentifier)
            TextField("Code identifier", text: $draft.codeIdentifier)
        case .any, .trustedSignature: EmptyView()
        }
    }
}

/// Why a rule is not active, in the order `RuleStore.isActive` checks (BUG-CFG-03). Every way `isActive` can say no has a reason here.
@MainActor enum InactiveRuleReasons {
    static func reasons(for rule: Rule, in store: RuleStore) -> [String] {
        var r: [String] = []
        if !store.settings.general.filterEnabled { r.append(tr("the network filter is off")) }
        if rule.enabled == false { r.append(tr("the rule is disabled")) }
        if let g = rule.groupID, let group = store.groups.first(where: { $0.id == g }) {
            if !group.enabled {
                r.append(tr("its group is disabled"))
            } else if let p = store.activeProfileID, group.disabledInProfiles?.contains(p) == true {
                r.append(tr("its group is switched off in the active profile"))
            }
        }
        if let p = rule.profileID, p != store.activeProfileID { r.append(tr("its profile is not active")) }
        if rule.lifetime?.kind == .untilDate, let d = rule.lifetime?.deadline, d <= store.now { r.append(tr("it has expired")) }
        return r
    }
    static func sentence(for rule: Rule, in store: RuleStore) -> String {
        let list = reasons(for: rule, in: store)
        return list.isEmpty ? tr("Inactive.") : String(format: tr("Inactive because %@."), list.joined(separator: ", "))
    }
}
