import SwiftUI

/// Why a list shows nothing, and the way on from there.
struct RulesEmptyView: View {
    @Environment(RulesScreenModel.self) private var screen
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    let actions: RuleActions
    let newRule: () -> Void
    let importing: () -> Void
    private var item: RuleSidebarItem { actions.item }
    private var locked: Bool { settingsStore.editingLocked }
    private var takesFiles: Bool { if case .blocklist(let id) = item { BlocklistChanges.takesFiles(id, mirror: mirror) } else { true } }

    var body: some View {
        if repository.rules.isEmpty && !item.isBlocklist {
            noRules
        } else if case .blocklist(let id) = item, mirror.pausedLists.contains(id) {
            paused
        } else if !screen.search.isEmpty {
            ContentUnavailableView {
                Label("No Results for “\(screen.search)”", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Search") { screen.search = "" }
            }
        } else if screen.query(item).filter.isActive {
            ContentUnavailableView {
                Label("No rule matches the filters", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Filters in the toolbar hide rules. Reset them to see every rule in this list.")
            } actions: {
                Button("Reset Filters") { change { $0.filter = RuleFilter() } }
            }
        } else if item.isBlocklist, screen.query(item).entryFilter != .all {
            ContentUnavailableView {
                Label("No entry matches", systemImage: item.symbol)
            } description: {
                Text("Choose All above to see every entry of this blocklist.")
            } actions: {
                Button("Show All Entries") { change { $0.entryFilter = .all } }
            }
        } else if let title = screen.hiddenChangesTitle(item) {
            hiddenChanges(title)
        } else {
            emptyList
        }
    }
    private func change(_ edit: (inout RuleListQuery) -> Void) {
        var query = screen.query(item)
        edit(&query)
        screen.setQuery(query, for: item)
    }
    private func hiddenChanges(_ title: String) -> some View {
        ContentUnavailableView {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: item.symbol)
            }
        } description: {
            Text("Choose All above to see every change.")
        } actions: {
            Button("Show All Changes") { screen.changeKind = .all }
        }
    }
    /// A list the service left out after crashes: its entries are saved, only not loaded.
    private var paused: some View {
        ContentUnavailableView {
            Label("This blocklist is off for now", systemImage: item.symbol)
        } description: {
            Text("The background service kept stopping, so it left this list out. It comes back when you restart the Mac or update the list.")
        }
    }
    private var noRules: some View {
        ContentUnavailableView {
            Label("No rules yet", systemImage: "list.bullet.rectangle")
        } description: {
            Text(
                """
                Rules decide which apps may connect to which sites. Make one or answer a question.
                """
            )
        } actions: {
            Button("New Rule", action: newRule).buttonStyle(.borderedProminent).disabled(locked)
        }
    }
    private var emptyList: some View {
        ContentUnavailableView {
            Label {
                Text(verbatim: item.emptyTitle)
            } icon: {
                Image(systemName: item.symbol)
            }
        } description: {
            Text(verbatim: takesFiles ? item.explanation + " " + item.emptyHint : item.explanation)
        } actions: {
            switch item {
            case .blocklist: if takesFiles { Button("Import List File…", action: importing).disabled(locked) }
            case .maintenance, .suggestion, .recentChanges, .recentlyUsed: EmptyView()
            default: Button("New Rule", action: newRule).disabled(locked)
            }
        }
    }
}
