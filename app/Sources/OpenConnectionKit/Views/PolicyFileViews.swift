import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// The card for blocklists kept as files: open one to look at its change, or write the lists in use.
struct PolicyFileCard: View {
    @Environment(RuleRepository.self) private var repository
    @State private var opening = false
    @State private var saving = false
    var body: some View {
        CardSection("Lists as Files") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Open Policy File…") { opening = true }
                    Button("Save Lists as Files…") { saving = true }.disabled(repository.blocklists.isEmpty)
                }
                Note("Keep blocklists as text files you can edit and copy to another Mac. Editing them changes nothing until you approve the change here.")
            }
        }
        .sheet(isPresented: $opening) { PolicyFileSheet() }
        .sheet(isPresented: $saving) { PolicyFileExportSheet() }
    }
}

/// Choose a policy file, look at what it changes, approve it, and go back.
struct PolicyFileSheet: View {
    /// A file dropped on the settings, to look at right away.
    var file: URL?
    @Environment(PolicyFileModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Lists as Files").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }
            Group {
                switch model.page {
                case .chooseFile: start
                case .review: if let review = model.review { PolicyFileReviewView(review: review) }
                case .finished: finished
                }
            }
            .transition(.opacity)
            if let problem = model.problem { ProblemText(problem) }
            Spacer(minLength: 0)
            HStack { buttons }
        }
        .padding(Theme.Spacing.pt20).frame(width: 540, height: model.page == .review ? 560 : 170)
        .motion(.standard, value: model.page).motion(.standard, value: model.problem)
        .interactiveDismissDisabled(model.approving)
        .onAppear {
            model.reset()
            if let file { Task { await model.open(file) } }
        }
    }

    private var start: some View {
        Text("Choose a policy file (.json) with its lists beside it. You see what it would change before anything happens.").foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var finished: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The change is in use.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow).spoken(tr("The change is in use."))
            Note("The lists from before are in the folder “previous” beside the file. Opening the policy file in it goes back.")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.page {
        case .chooseFile:
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Choose File…", action: choose).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.busy)
        case .review:
            Button("Other File…", action: choose).disabled(model.busy)
            Spacer()
            // An approval under way cannot be taken back halfway.
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.approving)
            Button("Approve") { Task { await model.approve() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!model.mayApprove)
        case .finished:
            Button("Go Back…") { Task { await model.goBack() } }.disabled(model.busy)
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).closesOnEscape { dismiss() }
        }
    }
    private func choose() {
        guard let url = OpenPanelByName.ask(for: ["json"]) else { return }
        Task { await model.open(url) }
    }
}

/// What the file changes: per list, then for all blocklists together.
struct PolicyFileReviewView: View {
    @Environment(PolicyFileModel.self) private var model
    @Environment(RuleRepository.self) private var repository
    let review: PolicyFileReview
    private var plan: PolicyFilePlan { review.plan }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: review.url.lastPathComponent).font(.headline).accessibilityAddTraits(.isHeader)
                ToolCard {
                    ForEach(plan.lists, id: \.group.id, content: row)
                    ForEach(plan.removedLists, id: \.id) { list in
                        LabeledContent(repository.groupName(list.id)) { Text("Removed").foregroundStyle(Theme.deny) }
                    }
                    ForEach(plan.newProfiles, id: \.id) { profile in LabeledContent(tr("New profile"), value: profile.name) }
                }
                if plan.isEmpty {
                    Label("Nothing to change.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    NameSection("Newly blocked", plan.newlyBlocked)
                    NameSection("Used in the last week and blocked from now on", review.recentlyUsed ?? [], tint: Theme.ask)
                    if review.recentlyUsed == nil {
                        Note("There is no history to show which sites you use would be blocked.")
                    } else if !review.readWholeHistory {
                        Note("The last week's history is too long to read whole, so only its latest part was looked at.")
                    }
                    NameSection("No longer blocked", plan.newlyUnblocked, tint: Theme.deny)
                    NameSection("No longer blocked in some profiles", plan.partlyUnblocked, tint: Theme.deny)
                    NameSection("Also allowed by one of your rules", review.alsoAllowed)
                }
                NameSection("Lines that were not used", review.unusedLines, tint: Theme.ask)
                if review.folder.file.mode == .preview {
                    Banner(text: "The file says it is only a preview, so it cannot be approved. Change its mode to “enforce” first.")
                } else if plan.weakens {
                    @Bindable var model = model
                    Toggle("I agree that sites blocked until now get through", isOn: $model.agreesToUnblock)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .alive()
    }

    private func row(_ change: PolicyFilePlan.ListChange) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(change.list.source.id) {
                HStack(spacing: 8) {
                    if change.isNew { Text("New list") }
                    if !change.isChange { Text("No change") }
                    if !change.added.isEmpty {
                        Text(verbatim: "+" + change.added.count.formatted()).foregroundStyle(Theme.allow).named(
                            tr("Added"), for: change.added.count.formatted())
                    }
                    if !change.removed.isEmpty {
                        Text(verbatim: "−" + change.removed.count.formatted()).foregroundStyle(Theme.deny).named(
                            tr("Removed"), for: change.removed.count.formatted())
                    }
                }.monospacedDigit()
            }
            if !change.profilesLost.isEmpty { Note(tr("Not in use in: %@", profiles(change.profilesLost))) }
            if !change.profilesGained.isEmpty { Note(tr("In use again in: %@", profiles(change.profilesGained))) }
            if !change.exceptionsAdded.isEmpty { Note(tr("Lets through: %@", change.exceptionsAdded.map(\.name).formatted())) }
            if !change.exceptionsRemoved.isEmpty { Note(tr("No longer lets through: %@", change.exceptionsRemoved.map(\.name).formatted())) }
            if !change.group.enabled { Note("This list is switched off and stays off.") }
        }
    }
    private func profiles(_ ids: [String]) -> String {
        ids.map { id in (repository.profiles + plan.newProfiles).first { $0.id == id }?.name ?? id }.formatted()
    }
}

/// Names under a title with their count, folded away. Long lists show their beginning; the files hold the rest.
private struct NameSection: View {
    let title: String
    let names: [String]
    let tint: Color
    init(_ title: String, _ names: [String], tint: Color = .secondary) {
        self.title = title
        self.names = names
        self.tint = tint
    }
    private static let limit = 200
    var body: some View {
        if !names.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(names.prefix(Self.limit), id: \.self) { Text(verbatim: $0).font(.callout.monospaced()).textSelection(.enabled) }
                    if names.count > Self.limit { Note(tr("The first %lld are shown.", Self.limit)) }
                }.padding(.leading, Theme.Spacing.pt4)
            } label: {
                LabeledContent(tr(title)) { Text(verbatim: names.count.formatted()).foregroundStyle(tint).monospacedDigit() }
            }
        }
    }
}

/// Which blocklists to write as files, and where.
struct PolicyFileExportSheet: View {
    @Environment(PolicyFileModel.self) private var model
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    @State private var left: Set<String> = []
    @State private var losses: [String]?
    private var chosen: Set<String> { Set(repository.blocklists.map(\.id)).subtracting(left) }

    var body: some View {
        SheetPage(
            "Save Lists as Files", text: losses == nil ? "The folder gets one text file for each list and the file “policy.json”." : nil, problem: model.problem
        ) {
            VStack(alignment: .leading, spacing: 8) { if let losses { saved(losses) } else { choice } }.transition(.card)
        } buttons: {
            if model.busy { ProgressView().controlSize(.small) }
            Spacer()
            if losses == nil {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
                Button("Choose Folder…", action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || model.busy)
            } else {
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).closesOnEscape { dismiss() }
            }
        }
        .interactiveDismissDisabled(model.busy)
        .onAppear { model.reset() }
    }
    private var choice: some View {
        CardSection {
            ForEach(repository.shownBlocklists, id: \.id) { list in
                RowSwitch(
                    repository.groupName(list.id),
                    isOn: Binding(get: { !left.contains(list.id) }, set: { if $0 { left.remove(list.id) } else { left.insert(list.id) } }))
            }
        }
    }
    @ViewBuilder private func saved(_ losses: [String]) -> some View {
        Label("The lists were saved.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow).spoken(tr("The lists were saved."))
        if !losses.isEmpty {
            Text("Not in the files:")
            ForEach(losses, id: \.self) { Note($0) }
        }
    }
    private func save() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let saved = await model.export(chosen, to: url)
            Motion.run(.standard) { losses = saved }
        }
    }
}

/// A file dropped on the rules: its rules, or nil for a policy file.
struct ImportedFile: Identifiable {
    let url: URL
    let rules: [Rule]?
    var id: URL { url }
}

/// Where the rules of a dropped file go.
struct RuleImportSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(RulesScreenModel.self) private var screen
    @Environment(ChangeHistory.self) private var history
    @Environment(\.dismiss) private var dismiss
    let name: String
    let rules: [Rule]
    var onImported: (String) -> Void
    @State private var target: String?
    @State private var strategy = RuleImportStrategy.retainExisting
    @State private var error: String?
    init(name: String, rules: [Rule], group: String?, onImported: @escaping (String) -> Void) {
        self.name = name
        self.rules = rules
        self.onImported = onImported
        _target = State(initialValue: group)
    }
    private var problem: String? { error ?? (target == nil ? screen.groupNameProblem(name) : nil) }

    var body: some View {
        SheetPage("Import Rules", problem: problem) {
            CardSection {
                ValueRow("File") { Text(verbatim: name).lineLimit(1).truncationMode(.middle) }
                ValueRow("Rules") { Text(verbatim: rules.count.formatted()) }
                ValueRow("Into") {
                    Picker("Into", selection: $target.moving(.standard)) {
                        Text("A New Group").tag(String?.none)
                        ForEach(repository.shownRuleGroups, id: \.id) { Text(repository.groupName($0.id)).tag(String?.some($0.id)) }
                    }.labelsHidden().fixedSize()
                }
                if target != nil {
                    ValueRow("Rules that are there already") {
                        Picker("Rules that are there already", selection: $strategy) {
                            Text("Merge, Prefer Existing").tag(RuleImportStrategy.retainExisting)
                            Text("Merge, Prefer Imported").tag(RuleImportStrategy.preferImported)
                            Text("Replace Existing Rules").tag(RuleImportStrategy.replaceGroup)
                        }.labelsHidden().fixedSize()
                    }
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Import", action: take).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(problem != nil && error == nil)
        }
    }
    private func take() {
        do {
            let imported = tr("%lld rules imported", count: rules.count)
            var about: [String] = []
            let group = try history.perform(tr("Import Rules"), saying: imported) {
                try screen.importRules(rules, into: target, named: name, strategy: strategy) { about = $0 }
            }
            if !about.isEmpty { history.say(([imported + "."] + about).joined(separator: " "), offersUndo: true) }
            onImported(group)
            dismiss()
        } catch { self.error = tr("Import failed: %@", errorText(error)) }
    }
}
