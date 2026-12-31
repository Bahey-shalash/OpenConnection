import SwiftUI
import PolicyCore

// MARK: Profiles

struct ProfilesPage: View {
    @Environment(QuickControls.self) private var controls
    @Environment(ProfileController.self) private var profiles
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(Navigator.self) private var navigator
    @Environment(ChangeHistory.self) private var history
    var open: (MainDestination) -> Void
    var newProfile: () -> Void
    @State private var renaming: String?
    @State private var newName = ""
    @State private var deleting: Profile?
    /// The profile whose networks and choices are open in a sheet.
    @State private var editing: Edited?
    private struct Edited: Identifiable { let id: String }
    @State private var pointedAt: String?
    /// The profile just made or given rules: it lights up for a moment and scrolls into view.
    @State private var fresh: String?
    @State private var problem: String?
    @FocusState private var focusedRow: String?
    @FocusState private var nameFocused: Bool
    private static let always = "always"

    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                page
            }
            .alive()
            .task(id: fresh) {
                guard let fresh else { return }
                Motion.run(.standard) { scroll.scrollTo(fresh) }
                guard await Linger.onNewRow() else { return }
                Motion.run(.standard) { self.fresh = nil }
            }
        }
        .navigationTitle("Profiles")
        // No row is picked on arrival: a lit "Always" would read as the profile in use.
        .task {
            await Task.yield()
            focusedRow = nil
        }
        .errorAlert($problem)
        .sheet(item: $editing) { ProfileEditSheet(profileID: $0.id) }
        .onChange(of: repository.shownProfiles.map(\.id)) { old, new in
            if let added = new.first(where: { !old.contains($0) }) {
                Motion.run(.lively) { fresh = added }
                focusedRow = added
            }
        }
        .confirmationDialog(
            Text(verbatim: deleting.map { tr("Delete %@?", $0.name) } ?? ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting
        ) { p in
            Button("Delete Profile and Its Rules", role: .destructive) { delete(p, rules: true) }
            Button("Delete Profile, Keep Rules Disabled") { delete(p, rules: false) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("A profile adds its own rules while it is on, for example at work or on the road. It can also switch single lists off.")
                    .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("New Profile…", action: newProfile).disabled(locked)
            }
            if let notice = controls.notice { DismissibleProblem(notice) { Motion.run(.standard) { controls.notice = nil } } }
            if !settingsStore.settings.security.allowProfileSwitching { Banner(text: ProfileError.switchingNotAllowed.description) }
            PageCard("Profiles") {
                profileRow(nil)
                ForEach(repository.shownProfiles, id: \.id) { profileRow($0).transition(.card) }
            }
            networkCard
        }
        .motion(.standard, value: repository.shownProfiles.map(\.id))
        .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
    }

    private var networkCard: some View {
        PageCard("Switch with the Network") {
            HStack {
                Text(
                    verbatim: settingsStore.settings.profiles.automaticSwitching
                        ? tr("The profile changes by itself when this Mac joins a network you linked to it.")
                        : tr("You change the profile yourself."))
                Spacer(minLength: 8)
                Button("Change…") { navigator.showSettings(.profiles) }.named(tr("Change…"), for: tr("Switch with the Network"))
            }
        }
    }

    private func profileRow(_ p: Profile?) -> some View {
        let id = p?.id ?? Self.always
        let active = repository.activeProfileID == p?.id
        return rowContent(p, active: active).background {
            RoundedRectangle(cornerRadius: Theme.Radius.pt6).fill(Color.accentColor.opacity(fresh == id || focusedRow == id ? 0.18 : 0))
                .padding(.horizontal, -Theme.Spacing.pt6).padding(.vertical, -Theme.Spacing.pt4)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { pointedAt = id } else if pointedAt == id { pointedAt = nil }
        }
        .focusable(renaming != id).focused($focusedRow, equals: id).focusEffectDisabled()
        .onTapGesture { focusedRow = id }
        .onMoveCommand { direction in move(direction) }
        .onKeyPress(.return) {
            guard let p, renaming == nil, !locked else { return .ignored }
            rename(p)
            return .handled
        }
        .onKeyPress(.space) {
            guard let p, renaming == nil, settingsStore.settings.security.allowProfileSwitching else { return .ignored }
            activate(active ? nil : p)
            return .handled
        }
        .onDeleteCommand { if let p, !locked { askToDelete(p) } }
        .spokenGroup(p.map { "\($0.name), \(active ? tr("On") : tr("Off"))" } ?? tr("Always"))
        .contextMenu { if let p { actions(p) } }
        .accessibilityActions { if let p, !locked { Button("Edit…") { editing = Edited(id: p.id) } } }
        .takes("Add to This Profile", accepting: [.rules], isOff: locked, cornerRadius: Theme.Radius.pt6) { items in
            add(items.compactMap(\.ruleIDs).flatMap { $0 }, to: p)
        }
        .id(id)
    }
    private func rowContent(_ p: Profile?, active: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                icon(p, active: active)
                titles(p)
                Spacer()
            }
            .contentShape(Rectangle())
            // A double click beside the buttons opens the profile. The row's own click still picks it at once.
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let p, renaming == nil, !locked { editing = Edited(id: p.id) } })
            if let p { editButton(p) }
            controls(p, active: active)
        }
    }
    /// Shows under the pointer and on the picked row. It keeps its room, so that nothing moves.
    private func editButton(_ p: Profile) -> some View {
        Button("Edit…") { editing = Edited(id: p.id) }.controlSize(.small).disabled(locked).named(tr("Edit…"), for: p.name)
            .opacity(pointedAt == p.id || focusedRow == p.id ? 1 : 0).motion(.quick, value: pointedAt == p.id)
    }
    private func icon(_ p: Profile?, active: Bool) -> some View {
        Image(systemName: p == nil ? "square.stack" : (active ? "person.crop.square.fill" : "person.crop.square")).font(.title3)
            .foregroundStyle(active && p != nil ? Color.accentColor : .secondary).contentTransition(.symbolEffect(.replace))
            .motion(.quick, value: active).frame(width: 26).accessibilityHidden(true)
    }
    private func titles(_ p: Profile?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let p, renaming == p.id {
                nameField(p)
            } else {
                Text(verbatim: p?.name ?? tr("Always")).fontWeight(.medium).lineLimit(1)
            }
            Text(
                verbatim: p.map { tr("Apps without a rule: %@", $0.mode.shortTitle) } ?? tr("Rules that apply whatever profile is on")
            ).font(.callout).foregroundStyle(.secondary)
        }
        // One stop: with two, VoiceOver landed on the second one when the row took the keyboard, and left out the name.
        .accessibilityElement(children: p != nil && renaming == p?.id ? .contain : .combine)
    }
    /// How many rules it has, and for a profile the menu and the switch.
    @ViewBuilder private func controls(_ p: Profile?, active: Bool) -> some View {
        Button {
            open(.rules(.profile(p?.id)))
        } label: {
            Text("\(RuleQuery.count(in: repository, item: .profile(p?.id))) rules").contentTransition(.numericText())
        }.controlSize(.small)
            .named(p?.name ?? tr("Always"), for: tr("%lld rules", count: RuleQuery.count(in: repository, item: .profile(p?.id))))
        if let p {
            Menu {
                actions(p)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(Text(verbatim: tr("More for %@", p.name)))
            MorphingText(active ? tr("On") : tr("Off")).font(.callout).foregroundStyle(active ? Color.accentColor : .secondary)
                .frame(width: 34, alignment: .trailing).accessibilityHidden(true)  // the switch says it
            NamedSwitch(p.name, isOn: Binding(get: { active }, set: { on in activate(on ? p : nil) }))
                .disabled(!settingsStore.settings.security.allowProfileSwitching)
        }
    }
    @ViewBuilder private func actions(_ p: Profile) -> some View {
        Button("Edit…") { editing = Edited(id: p.id) }.disabled(locked)
        Button("Show Rules") { open(.rules(.profile(p.id))) }
        Button("Rename") { rename(p) }.disabled(locked)
        Button(repository.hasRules(inProfile: p.id) ? "Delete Profile…" : "Delete Profile", role: .destructive) { askToDelete(p) }.disabled(locked)
    }

    // MARK: name

    private func nameField(_ p: Profile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Profile name", text: $newName).labelsHidden().accessibilityLabel("Profile name").textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                .focused($nameFocused)
                // Only Return keeps the focus here: a click on another row has already given it to that one.
                .onSubmit {
                    finishRenaming(p)
                    focusedRow = p.id
                }
                .onExitCommand { renaming = nil }
                .onChange(of: nameFocused) { _, focused in if !focused { finishRenaming(p) } }
                .onAppear { nameFocused = true }
            if let problem = profiles.nameProblem(newName, for: p.id) {
                Text(verbatim: problem.description).font(.callout).foregroundStyle(Theme.deny).spoken(problem.description)
            }
        }
    }
    private func rename(_ p: Profile) {
        newName = p.name
        renaming = p.id
    }
    /// Saves on Return and on leaving the field. A name that cannot be saved leaves the old one.
    private func finishRenaming(_ p: Profile) {
        guard renaming == p.id else { return }
        renaming = nil
        guard newName.trimmingCharacters(in: .whitespacesAndNewlines) != p.name, profiles.nameProblem(newName, for: p.id) == nil else { return }
        act { try history.perform(tr("Rename Profile")) { try profiles.rename(p.id, to: newName) } }
    }

    // MARK: actions

    private func activate(_ p: Profile?) {
        controls.activateProfile(p?.id)
        if controls.notice == nil { history.say(p.map { tr("%@ is on", $0.name) } ?? tr("No profile is on")) }
    }
    private func add(_ ids: [String], to p: Profile?) {
        act {
            var changed = 0
            try history.perform(p == nil ? tr("Apply Always") : tr("Add to Profile")) { changed = try profiles.move(rules: ids, to: p?.id) }
            guard changed > 0 else { return }
            history.say(
                p.map { tr("%lld rules now apply only while %@ is on", count: changed, $0.name) } ?? tr("%lld rules now always apply", count: changed),
                offersUndo: true)
            Motion.run(.lively) { fresh = p?.id ?? Self.always }
        }
    }
    /// Only a profile with rules leaves something to choose. Without any it goes at once, and Undo brings it back.
    private func askToDelete(_ p: Profile) {
        if repository.hasRules(inProfile: p.id) { deleting = p } else { delete(p, rules: true) }
    }
    private func delete(_ p: Profile, rules: Bool) {
        let ids = repository.shownProfiles.map(\.id)
        let i = ids.firstIndex(of: p.id) ?? 0
        act {
            try history.perform(tr("Delete Profile"), saying: tr("%@ deleted", p.name)) { try repository.deleteProfile(p.id, deleteRules: rules) }
            focusedRow = i + 1 < ids.count ? ids[i + 1] : i > 0 ? ids[i - 1] : Self.always
        }
    }
    private func move(_ direction: MoveCommandDirection) {
        let all = [Self.always] + repository.shownProfiles.map(\.id)
        guard direction == .up || direction == .down, let row = focusedRow, let i = all.firstIndex(of: row) else { return }
        focusedRow = all[min(max(i + (direction == .down ? 1 : -1), 0), all.count - 1)]
    }
    private func act(_ change: () throws -> Void) {
        do { try change() } catch { problem = errorText(error) }
    }
}

/// A profile's name, mode and networks, opened from its row: the same fields as beside its rules.
private struct ProfileEditSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    let profileID: String
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            ProfileInspector(profileID: profileID, error: $problem)
            Divider()
            HStack {
                Spacer()
                // Escape only: Return in the Wi-Fi field adds the network.
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(Theme.Spacing.pt10)
        }
        .frame(width: 460, height: 560)
        .errorAlert($problem)
        .onChange(of: repository.profiles.contains { $0.id == profileID }) { _, there in if !there { dismiss() } }
    }
}
