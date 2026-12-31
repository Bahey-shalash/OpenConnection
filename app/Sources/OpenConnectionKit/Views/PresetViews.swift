import SwiftUI

/// Balanced and Strict as two cards that say what each lets through. The welcome and the settings show the same ones.
struct PresetCards: View {
    /// The card that is ticked; nil for settings of the person's own.
    let selected: FirewallPreset?
    let pick: (FirewallPreset) -> Void
    var body: some View {
        VStack(spacing: 10) { ForEach(FirewallPreset.allCases, id: \.self) { card($0) } }
    }
    private func card(_ preset: FirewallPreset) -> some View {
        let on = selected == preset
        return Button {
            Motion.run(.standard) { pick(preset) }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.title2).foregroundStyle(on ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: preset.title).font(.headline)
                    Text(verbatim: preset.newApps).fontWeight(.medium)
                    Text(verbatim: preset.summary)
                    Text(verbatim: preset.allowed).foregroundStyle(.secondary)
                    Text(verbatim: preset.blocked).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.pt14).contentShape(Rectangle())
            .background(on ? Color.accentColor.opacity(0.12) : Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.pt12).strokeBorder(on ? Color.accentColor : .clear))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The one place where the preset is changed later. It says which one is on, or that the settings are the person's own.
struct PresetSection: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @Environment(Navigator.self) private var navigator
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How Strict").font(.headline).foregroundStyle(.secondary).padding(.leading, Theme.Spacing.pt4).accessibilityAddTraits(.isHeader)
            PresetCards(selected: repository.preset) { history.use($0, in: repository) }.disabled(settingsStore.editingLocked)
            // The level includes this choice: the same control as on Home, so either one moves the other.
            CardSection { NewAppsPicker().disabled(settingsStore.editingLocked) }
            VStack(alignment: .leading, spacing: 4) {
                if repository.preset == nil, !repository.isUnused {
                    Note("On now: your own settings. Choose Balanced or Strict to replace them.")
                }
                Note("Your rules, lists and history stay as they are.")
                if repository.activeProfileID != nil { Button("Show Profiles") { navigator.open(.profiles) }.buttonStyle(.link).font(.callout) }
            }
            .padding(.leading, Theme.Spacing.pt4)
        }
        .motion(.standard, value: repository.preset)
    }
}
