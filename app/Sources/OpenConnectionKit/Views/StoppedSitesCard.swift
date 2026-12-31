import SwiftUI
import PolicyCore

/// "Blocked Lately": what was stopped, with the way to let it through.
struct StoppedSitesCard: View {
    @Environment(HomeModel.self) private var home
    @State private var held: [MonitorConnection]?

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
                .contextMenu { SiteMenu(host: c.displayHost, app: c.processPath, ruleID: c.ruleID) }
            }
        }
        .motion(.standard, value: blocked.map(\.id)).holds($held, as: fresh)
    }
}
