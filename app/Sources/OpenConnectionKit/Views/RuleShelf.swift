import SwiftUI

/// The groups and profiles, to drag rules onto. The list chooser is a menu, so they cannot take a drop there.
struct RuleShelf: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    let actions: RuleActions

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Text("Drag rules onto").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                ForEach(repository.groupsTakingRules(), id: \.id) { group in
                    chip(repository.groupName(group.id), kind: tr("Group"), symbol: "folder", tint: Theme.Kind.group.tint, to: .group(group.id)) { ids in
                        actions.move(ids, toGroup: group.id)
                    }
                }
                ForEach(repository.shownProfiles, id: \.id) { profile in
                    chip(profile.name, kind: tr("Profile"), symbol: "person.crop.square", tint: Theme.Kind.profile.tint, to: .profile(profile.id)) { ids in
                        actions.add(ids, toProfile: profile.id)
                    }
                }
            }.padding(Theme.Spacing.pt4)
        }.scrollIndicators(.never)
    }
    private func chip(
        _ name: String, kind: String, symbol: String, tint: Color, to scope: RuleSidebarItem, take: @escaping (Set<String>) -> Void
    ) -> some View {
        Button {
            actions.showScope(scope)
        } label: {
            Label {
                Text(verbatim: name).lineLimit(1)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            .font(.callout).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt6).frame(minWidth: 110)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
        }
        .buttonStyle(PressableRow(cornerRadius: Theme.Radius.pt8)).named(kind, for: name)
        .takes("Move Here", accepting: [.rules], isOff: settingsStore.editingLocked, cornerRadius: Theme.Radius.pt8) { items in
            take(Set(items.compactMap(\.ruleIDs).joined()))
        }
    }
}
