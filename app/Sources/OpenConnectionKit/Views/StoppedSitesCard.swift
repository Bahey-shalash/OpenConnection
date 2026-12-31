import SwiftUI
import PolicyCore

/// "Blocked Lately": what was stopped, with the way to let it through.
struct StoppedSitesCard: View {
    @Environment(HomeModel.self) private var home
    @Environment(SettingsStore.self) private var settingsStore
    private let changes: BlockingChanges
    @State private var held: [MonitorConnection]?

    init(page: BlockingPageState) { changes = BlockingChanges(page: page) }
    private var locked: Bool { settingsStore.editingLocked }

    var body: some View {
        let fresh = home.blockedLately(limit: 8)
        let blocked = SteadyLines.shown(fresh, held: held)
        return PageCard("Blocked Lately") {
            if blocked.isEmpty { NothingBlockedRow() }
            ForEach(blocked) { c in
                HStack(spacing: 8) {
                    AppAndPlace(path: c.processPath, place: c.displayHost)
                    Spacer(minLength: 8)
                    WhyButton(connection: c)
                    AllowMenu(connection: c)
                }
                .contentShape(Rectangle()).carries(.site(c.displayHost))
                .contextMenu { actions(c.displayHost) }
            }
        }
        .motion(.standard, value: blocked.map(\.id)).holds($held, as: fresh)
    }
    @ViewBuilder private func actions(_ name: String) -> some View {
        Button("Copy") { Pasteboard.copy(name) }
        Button("Allow Anyway") { changes.allowInstead([name]) }.disabled(locked || IPAddressSyntax.isValid(name))
        Button("Block for Every App") { changes.block(SiteEntry.host(in: name).map { [SiteEntry.toBlock($0)] } ?? []) }.disabled(
            locked || SiteEntry.host(in: name) == nil)
    }
}
