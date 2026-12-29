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
    @Environment(PolicyFileModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Lists as Files").font(.title3.weight(.semibold))
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }
            switch model.page {
            case .chooseFile: start
            case .review: if let review = model.review { PolicyFileReviewView(review: review) }
            case .finished: finished
            }
            if let problem = model.problem {
                Text(verbatim: problem).font(.callout).foregroundStyle(Theme.deny).textSelection(.enabled).lineLimit(8)
            }
            Spacer(minLength: 0)
            HStack { buttons }
        }
        .padding(Theme.Spacing.pt20).frame(width: 540, height: model.page == .review ? 560 : 260)
        .onAppear { model.reset() }
    }

    private var start: some View {
        Text("Choose a policy file (.json) with its lists beside it. You see what it would change before anything happens.").foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var finished: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The change is in use.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow)
            Note("The lists from before are in the folder “previous” beside the file. Opening the policy file in it goes back.")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.page {
        case .chooseFile:
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Choose File…", action: choose).keyboardShortcut(.defaultAction).disabled(model.busy)
        case .review:
            Button("Other File…", action: choose).disabled(model.busy)
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Approve") { Task { await model.approve() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!model.mayApprove)
        case .finished:
            Button("Go Back…") { Task { await model.goBack() } }.disabled(model.busy)
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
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
                Text(verbatim: review.url.lastPathComponent).font(.headline)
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
                    if review.recentlyUsed == nil { Note("There is no history to show which sites you use would be blocked.") }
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
    }

    private func row(_ change: PolicyFilePlan.ListChange) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(change.list.source.id) {
                HStack(spacing: 8) {
                    if change.isNew { Text("New list") }
                    if !change.isChange { Text("No change") }
                    if !change.added.isEmpty { Text(verbatim: "+" + change.added.count.formatted()).foregroundStyle(Theme.allow) }
                    if !change.removed.isEmpty { Text(verbatim: "−" + change.removed.count.formatted()).foregroundStyle(Theme.deny) }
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
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Lists as Files").font(.title3.weight(.semibold))
            if let losses { saved(losses) } else { choice }
            if let problem = model.problem { Text(verbatim: problem).font(.callout).foregroundStyle(Theme.deny).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Spacer()
                if losses == nil {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Choose Folder…", action: save).keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || model.busy)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Theme.Spacing.pt20).frame(width: 440)
        .onAppear { model.reset() }
    }
    private var choice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The folder gets one text file for each list and the file “policy.json”.").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(repository.blocklists, id: \.id) { list in
                Toggle(
                    repository.groupName(list.id),
                    isOn: Binding(get: { !left.contains(list.id) }, set: { if $0 { left.remove(list.id) } else { left.insert(list.id) } }))
            }
        }
    }
    @ViewBuilder private func saved(_ losses: [String]) -> some View {
        Label("The lists were saved.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow)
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
        Task { losses = await model.export(chosen, to: url) }
    }
}
