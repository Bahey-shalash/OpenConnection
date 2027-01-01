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
        return tr("User %lld", Int(id))
    }
    static func symbol(_ id: UInt32?) -> String {
        guard let id else { return "person.2" }
        if id == 0 { return "gearshape" }
        return id == getuid() ? "person" : "person.crop.circle"
    }
}

/// Icon of the app a rule is about: the app's own, or a symbol for a rule about any app or about a signature.
struct RuleProcessIcon: View {
    let pattern: IdentityPattern?
    var size: CGFloat = 24
    var body: some View {
        if let path = KnownPrograms.shared.path(of: pattern) {
            AppIcon(path: path, size: size)
        } else {
            Image(systemName: symbol).font(.system(size: size * 0.8)).foregroundStyle(.secondary).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
    private var symbol: String {
        guard let pattern else { return "app.dashed" }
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
                    Text(verbatim: fact.0 + ":").foregroundStyle(.secondary).gridColumnAlignment(.trailing).accessibilityHidden(true)
                    Text(verbatim: fact.1).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true).readsAs(fact.1, of: fact.0)
                }
            }
        }.font(.callout)
    }
}

/// Editor for every `Rule` field. Saves only a rule that PolicyCore accepts.
struct RuleEditorView: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    /// The new rule being made. A rule that exists keeps its half-edited state in the screen model, to be there after a look at another one.
    @State private var newDraft: RuleDraft
    /// The new rule as the sheet would open it with nothing typed before.
    @State private var blank: RuleDraft
    /// The sheet came back with what was typed into it before.
    @State private var resumed = false
    private let prefilled: Bool
    private let rule: Rule?
    let style: RuleEditorStyle
    /// Told the saved rule's ID, or nil when nothing was made.
    var onDone: ((String?) -> Void)?
    @State private var error: String?
    @State private var showRestrictions = false
    @State private var showOptions: Bool
    @FocusState private var focus: EditorField?

    /// `now` starts the draft of the rule: the caller's clock, read when the editor opens.
    init(
        now: Date, rule: Rule?, group: String? = nil, profile: String? = nil, prefill: [Carried] = [], style: RuleEditorStyle = .inspector,
        onDone: ((String?) -> Void)? = nil
    ) {
        self.onDone = onDone
        self.style = style
        self.rule = rule
        var start = RuleDraft(now: now)
        start.groupID = group
        start.profileID = profile
        start.fill(from: prefill)
        _newDraft = State(initialValue: start)
        _blank = State(initialValue: start)
        prefilled = !prefill.isEmpty
        _showOptions = State(initialValue: style == .inspector)
    }
    private var isNew: Bool { rule == nil }
    private var form: Binding<RuleDraft> {
        guard let rule else { return $newDraft }
        let screen = screen
        return Binding(get: { screen.draft(for: rule) }, set: { screen.keep($0, for: rule) })
    }
    private var draft: RuleDraft { form.wrappedValue }
    private var issues: [ValidationIssue] { draft.validate(now: repository.now) }
    private var locked: Bool { settingsStore.editingLocked }
    private var changed: Bool { rule.map { screen.hasDraft($0.id) } ?? true }
    private var maySave: Bool { changed && !locked && !draft.hasErrors }
    /// Those of the rule as it is saved: whoever tries another one can go back to it.
    private var lifetimeKinds: [LifetimeKind] { RuleDraft.offeredLifetimeKinds(current: rule?.lifetime?.kind ?? .forever) }

    var body: some View {
        let form = form
        VStack(spacing: 0) {
            Form {
                Section { header }
                Section("App") {
                    IdentityEditor(
                        label: "Which app", draft: form.process, options: [.any, .path, .codeID, .teamAndCodeID, .trustedSignature], focus: $focus
                    )
                    .takes("Use This App", accepting: [.app], isOff: locked, take)
                    problems("App")
                    IdentityEditor(
                        label: "Through a helper", draft: form.via, options: [.any, .path, .codeID, .teamAndCodeID], title: \.helperTitle, focus: $focus)
                    Text("A helper is a program the app connects through, such as the shell inside Terminal.").font(.callout).foregroundStyle(.secondary)
                    problems("Via")
                    Toggle("Only for one user", isOn: form.restrictToUser.moving(.standard))
                    if draft.restrictToUser { Stepper("User ID \(draft.userID)", value: form.userID, in: 0...100_000) }
                    problems("User")
                }
                Section("Connection") {
                    Picker("Decision", selection: form.decision) {
                        ForEach(Action.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag(Action?.some($0)) }
                    }.pickerStyle(.segmented)
                    if let kind = draft.presentation { Text(verbatim: kind.explanation).font(.callout).foregroundStyle(.secondary) }
                    Picker("Direction", selection: form.direction) {
                        Text("Any").tag(Direction?.none)
                        Text("Outgoing").tag(Direction?.some(.outgoing))
                        Text("Incoming").tag(Direction?.some(.incoming))
                    }
                    Picker("Site", selection: form.destinationKind.moving(.standard)) {
                        ForEach(DestinationKind.editable, id: \.self) { Text($0.title).tag($0) }
                    }
                    .takes("Use This Site", accepting: [.site], isOff: locked, take)
                    if draft.needsDestinationText {
                        TextField("Names or addresses", text: form.destinationText, prompt: Text("Separate several with commas"), axis: .vertical)
                            .lineLimit(1...4).focused($focus, equals: .place)
                            .takes("Use This Site", accepting: [.site], isOff: locked, take)
                    }
                    problems("Remote")
                    DisclosureGroup("Only some ports or protocols", isExpanded: $showRestrictions.moving(.standard)) {
                        TextField("Ports", text: form.ports, prompt: Text("Any, or for example 443, 8000-8100"))
                        problems("Ports")
                        Picker("Protocol", selection: form.transport) {
                            Text("Any").tag(Transport?.none)
                            Text("TCP").tag(Transport?.some(.tcp))
                            Text("UDP").tag(Transport?.some(.udp))
                            Text("ICMP").tag(Transport?.some(.icmp))
                            // An imported rule names its protocol by number. Without its row the menu would be blank.
                            if draft.transport == .other { Text("Another protocol").tag(Transport?.some(.other)) }
                        }
                        TextField("Protocol number", text: form.customProtocolNumber, prompt: Text("Any, or 1 to 255"))
                        problems("Protocol")
                    }
                }
                if style == .inspector {
                    Section("More Options") { options }
                } else {
                    Section { DisclosureGroup("More Options", isExpanded: $showOptions.moving(.standard)) { options } }
                }
                Section("Notes") {
                    // Over the whole row. Beside its name the empty field was a few points wide.
                    TextField("Notes", text: form.notes, axis: .vertical).labelsHidden().lineLimit(2...6)
                        .focused($focus, equals: .notes)
                }
            }
            .formStyle(.grouped).alive().disabled(locked).motion(.standard, value: issues.map(\.id))
            // Return in a field saves. In the sheet the main button does that.
            .onSubmit { if style == .inspector && maySave { save() } }
            Divider()
            HStack {
                if resumed { StartOverButton(action: startOver) }
                if let error { ProblemText(error).lineLimit(3) }
                if isNew && !draft.isChosen { Text("Choose what the rule is about.").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if isNew {
                    Button("Cancel") { onDone?(nil) }.keyboardShortcut(.cancelAction)
                    Button("Create Rule", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!maySave || !draft.isChosen)
                } else {
                    Button("Discard") {
                        if let rule { screen.discardDraft(rule.id) }
                        error = nil
                    }.disabled(!changed).help("Go back to the saved rule")
                    // Return stays with the list, where it opens the editor.
                    // Switched off, it would keep a wash of the accent colour and look as if there was something to save.
                    Button("Save", action: save).buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                        .tint(maySave ? nil : .gray).disabled(!maySave)
                }
            }.padding(Theme.Spacing.pt10)
        }
        .onAppear {
            if isNew { resume() }
            showRestrictions = draft.transport != nil || !draft.ports.isEmpty || !draft.customProtocolNumber.isEmpty
            if isNew { focus = firstEmptyField } else { takeKeyboard() }
        }
        .onChange(of: screen.editorRequests) { takeKeyboard() }
        .onChange(of: newDraft) { keepNewDraft() }
    }

    /// Brings back what was typed and not made. A sheet opened by a drop shows what was dropped instead.
    private func resume() {
        guard !prefilled, let kept = screen.newRuleDraft.kept else { return }
        let back = kept.resumed(in: blank, groups: Set(repository.groupsTakingRules().map(\.id)), profiles: Set(repository.profiles.map(\.id)))
        var empty = RuleDraft(id: back.id, now: repository.now)
        empty.groupID = blank.groupID
        empty.profileID = blank.profileID
        blank = empty
        newDraft = back
        resumed = true
    }
    private func keepNewDraft() {
        let typed = newDraft.differs(from: blank)
        // Opened by a drop and left as it was, the sheet leaves alone what was typed before.
        if typed || !prefilled { screen.newRuleDraft.keep(newDraft, isBlank: !typed) }
    }
    private func startOver() {
        screen.newRuleDraft.clear()
        Motion.run(.standard) {
            newDraft = blank
            showRestrictions = false
            resumed = false
        }
    }

    /// Return or a double click on a rule puts the keyboard in its editor.
    private func takeKeyboard() {
        if style == .inspector && screen.takeEditorRequest() { focus = firstEmptyField ?? .notes }
    }
    /// The first field that waits for text. None in a new rule for any app and any place: the notes at the end would scroll the sheet away.
    private var firstEmptyField: EditorField? {
        draft.process.mode == .path ? .path : draft.needsDestinationText ? .place : nil
    }
    private func take(_ items: [Carried]) {
        var draft = draft
        if draft.fill(from: items) { Motion.run(.lively) { form.wrappedValue = draft } }
    }
    /// What is wrong, under the field it is about.
    @ViewBuilder private func problems(_ field: String) -> some View {
        ForEach(issues.filter { $0.field == field }) { issue in
            Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon" : "exclamationmark.triangle")
                .foregroundStyle(issue.severity == .error ? Theme.deny : Theme.ask).font(.callout).transition(.card)
                .named(issue.severity == .error ? tr("Error") : tr("Warning"), for: issue.message)
        }
    }

    // MARK: the rarely used fields

    @ViewBuilder private var options: some View {
        let form = form
        Toggle("On", isOn: form.enabled)
        Picker("Lasts", selection: form.lifetimeKind.moving(.standard)) {
            ForEach(lifetimeKinds, id: \.self) { Text($0.title).tag($0) }
        }
        if draft.lifetimeKind == .untilDate { DatePicker("Ends", selection: form.deadline) }
        problems("Lifetime")
        Picker("Profile", selection: form.profileID) {
            Text("Every profile").tag(String?.none)
            ForEach(repository.shownProfiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
        }
        Picker("Group", selection: form.groupID) {
            Text("No group").tag(String?.none)
            ForEach(repository.groupsTakingRules(besides: rule?.groupID), id: \.id) { Text(repository.groupName($0.id)).tag(String?.some($0.id)) }
        }
        Picker("Priority", selection: Binding(get: { draft.priorityLevel }, set: { form.wrappedValue.priorityLevel = $0 })) {
            ForEach(PriorityLevel.allCases) { Text($0.title).tag($0) }
        }
        problems("Priority")
        Text("A rule of higher priority always wins, for example over a blocklist.").font(.callout).foregroundStyle(.secondary)
        Toggle("Leave these connections out of the Map", isOn: form.hideFromMonitor)
        Toggle("Show a notification", isOn: form.notify)
        Toggle("Play a sound", isOn: form.playSound)
        Toggle("Check the app's identity strictly", isOn: form.requiresLocalIdentityBaseline)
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
                    if let line = isNew ? tr("New Rule") : hiddenPath {
                        Text(verbatim: line).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                }
                Spacer(minLength: 0)
            }
            Text(verbatim: sentence).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .padding(Theme.Spacing.pt10)
                .background((draft.decision?.tint ?? .secondary).opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
                .textSelection(.enabled)
            if !isNew {
                stateNotices
                RuleFactsGrid(facts: Self.facts(of: repository.metadata(for: draft.id)))
            }
        }
    }
    @ViewBuilder private var stateNotices: some View {
        let meta = repository.metadata(for: draft.id)
        if !meta.approved {
            EditorNotice(
                symbol: "circle.fill", tint: .blue, title: tr("New"), text: tr("This rule is waiting for your review."), buttonTitle: tr("Approve")
            ) {
                do {
                    try repository.guardService()
                    repository.approve(ruleIDs: [draft.id])
                    history.say(tr("%lld rules approved", count: 1))
                } catch { history.say(errorText(error)) }
            }
        }
        if let rule = repository.rule(draft.id), !repository.isActive(rule) {
            EditorNotice(symbol: "moon.zzz", tint: .secondary, title: tr("Inactive"), text: inactiveReasons(rule))
        }
    }
    /// Where the program is, when no field below shows it.
    private var hiddenPath: String? { draft.process.mode == .path ? nil : draft.process.pattern()?.path }
    /// What is known about a rule and stands in no field of the editor.
    static func facts(of meta: RuleMetadata) -> [(String, String)] {
        var out: [(String, String)] = []
        if meta.createdAt != .distantPast {
            out.append((tr("Created"), meta.createdAt.formatted(date: .abbreviated, time: .shortened)))
            out.append((tr("Modified"), meta.modifiedAt.formatted(date: .abbreviated, time: .shortened)))
        }
        out.append((tr("Used"), meta.useCount > 0 ? "\(meta.useCount)×" : tr("never")))
        if let used = meta.lastUsedAt { out.append((tr("Last"), used.formatted(date: .abbreviated, time: .shortened))) }
        return out
    }
    private var sentence: String {
        guard let rule = try? draft.makeRule() else { return tr("Fill in the marked fields to see what this rule does.") }
        return RuleSummary.describe(rule)
    }
    private func inactiveReasons(_ rule: Rule) -> String { InactiveRuleReasons.sentence(for: rule, in: repository) }

    private func save() {
        do {
            let draft = draft
            try history.perform(isNew ? tr("New Rule") : tr("Change Rule")) { try screen.save(draft, isNew: isNew) }
            error = nil
            if isNew { screen.newRuleDraft.clear() }
            onDone?(draft.id)
        } catch { self.error = errorText(error) }
    }
}

/// The text fields of the editor that can be given the keyboard.
private enum EditorField { case path, place, notes }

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
        .padding(Theme.Spacing.pt10).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
    }
}

private struct IdentityEditor: View {
    let label: String
    @Binding var draft: RuleDraft.IdentityDraft
    let options: [IdentificationMode]
    var title: KeyPath<IdentificationMode, String> = \.title
    var focus: FocusState<EditorField?>.Binding
    var body: some View {
        Picker(LocalizedStringKey(label), selection: $draft.mode.moving(.standard)) { ForEach(options) { Text($0[keyPath: title]).tag($0) } }
        switch draft.mode {
        case .path:
            // A path is longer than the column is wide. In one line its end was cut off, and that is the part that names the program.
            if label == "Which app" {
                TextField("Location of the program", text: $draft.path, axis: .vertical).focused(focus, equals: .path).named(
                    tr(label), for: tr("Location of the program"))
            } else {
                TextField("Location of the program", text: $draft.path, axis: .vertical).named(tr(label), for: tr("Location of the program"))
            }
        case .codeID:
            TextField("Code identifier", text: $draft.codeIdentifier, prompt: Text(verbatim: "com.example.app"))
                .named(tr(label), for: tr("Code identifier"))
        case .teamAndCodeID:
            TextField("Developer team", text: $draft.teamIdentifier).named(tr(label), for: tr("Developer team"))
            TextField("Code identifier", text: $draft.codeIdentifier, prompt: Text(verbatim: "com.example.app"))
                .named(tr(label), for: tr("Code identifier"))
        case .any, .trustedSignature: EmptyView()
        }
    }
}
