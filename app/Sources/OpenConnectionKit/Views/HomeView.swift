import SwiftUI
import PolicyCore

/// The first page: is this Mac protected, does anything need an answer, and where did the Mac connect. In that order, because that is the
/// order in which people ask.
struct HomeView: View {
    @Environment(HomeModel.self) private var home
    @Environment(AppsScreenModel.self) private var apps
    @Environment(MonitorScreenModel.self) private var monitor
    var open: (MainDestination) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ProtectionCard(repair: { open(.status(.components)) })
                needs
                unusual
                mapCard
                HStack(alignment: .top, spacing: 22) {
                    blockedCard
                    recentCard
                }
            }
            .motion(.standard, value: home.needs).motion(.standard, value: home.unusual.map(\.process))
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.wide).frame(maxWidth: .infinity)
        }
        .navigationTitle("Home")
        .task {
            monitor.feed.watch()
            monitor.mapOnHome = true
            defer {
                monitor.feed.unwatch()
                monitor.mapOnHome = false
            }
            await monitor.refresh()
            while !Task.isCancelled {
                await home.readUnusual()
                try? await monitor.feed.clock.sleep(for: 600)
            }
        }
    }

    // MARK: needs you

    @ViewBuilder private var needs: some View {
        let needs = home.needs
        if !needs.isEmpty {
            PageCard("Needs You") { ForEach(needs) { need($0).transition(.card) } }.transition(.card)
        }
    }
    private func need(_ n: HomeNeed) -> some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(n)).font(.title3).foregroundStyle(n.isUrgent ? Theme.ask : .secondary).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: n.title).fontWeight(.medium)
                Text(verbatim: n.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            Button(tr(n.action)) { open(n.destination) }.fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
    private static func symbol(_ n: HomeNeed) -> String {
        switch n {
        case .questions: "questionmark.bubble.fill"
        case .listFailed: "arrow.triangle.2.circlepath"
        case .rulesToReview: "checklist"
        case .rulesSuggested: RuleSidebarItem.proposed.symbol
        }
    }

    // MARK: out of the ordinary

    /// Shows only on a day with something in it. Nothing here asks for an answer.
    @ViewBuilder private var unusual: some View {
        if !home.unusual.isEmpty {
            PageCard("Unusual Today") {
                ForEach(home.unusual, id: \.process) { program in
                    HStack(spacing: 8) {
                        AppAndPlace(path: program.process, place: tr("%lld places it never talked to before", count: program.newServerCount))
                        Spacer(minLength: 8)
                        Button("Look") { open(.apps(program.process)) }
                    }
                }
            }
            .transition(.card)
        }
    }

    // MARK: the map

    private var mapCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Where Your Mac Connects").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(verbatim: home.daySummary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .contentTransition(.numericText()).motion(.quick, value: home.daySummary)
            }
            ZStack(alignment: .topTrailing) {
                GeoMapView(preview: true)
                Button {
                    open(.activity)
                } label: {
                    Label("Open Map", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .controlSize(.large).padding(Theme.Spacing.pt12)
                // The map is dark in both appearances, so what lies on it is too.
                .environment(\.colorScheme, .dark)
            }
            .frame(height: 320)
        }
    }

    // MARK: blocked and recent

    private var blockedCard: some View {
        let blocked = home.blockedLately(limit: 5)
        return PageCard("Blocked Lately") {
            Button("Show All") { open(.blocklists) }.buttonStyle(.link)
        } content: {
            if blocked.isEmpty { EmptyRow("Nothing was blocked in the last 24 hours.") }
            ForEach(blocked) { c in
                HStack(spacing: 8) {
                    AppAndPlace(path: c.processPath, place: c.displayHost)
                    Spacer(minLength: 8)
                    WhyButton(connection: c)
                    AllowMenu(connection: c)
                }
                .transition(.card)
            }
        }
        .motion(.standard, value: blocked.map(\.id)).frame(maxWidth: .infinity)
    }

    /// New apps when there are any, else the busiest ones: a new app is the more useful thing to notice.
    private var recentCard: some View {
        let new = Array(apps.newApps().prefix(5))
        let list = new.isEmpty ? Array(apps.entries.prefix(5)) : new
        return PageCard(new.isEmpty ? "Active Apps" : "New Apps Today") {
            Button("Show All") { open(.apps()) }.buttonStyle(.link)
        } content: {
            if list.isEmpty { EmptyRow("Apps show up here as soon as they connect.") }
            ForEach(list) { e in
                Button {
                    open(.apps(e.path))
                } label: {
                    HStack(spacing: 8) {
                        AppAndPlace(path: e.path, place: tr("%lld places", count: e.places.count))
                        Spacer(minLength: 8)
                        Text(verbatim: e.lastSeen.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).transition(.card)
            }
        }
        .motion(.standard, value: list.map(\.path)).frame(maxWidth: .infinity)
    }
}

/// "Allow" on something that was blocked: for a moment, or for good.
struct AllowMenu: View {
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(Simulation.self) private var simulation
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    let connection: MonitorConnection
    @State private var isListed = false
    var body: some View {
        Menu("Allow") {
            // The lists hold for every app, so an exception from them does too. The menu says so before the click.
            Section(isListed ? tr("For Every App, Because a List Blocks It") : tr("For This App")) {
                Button("For 5 Minutes") { allow(.fiveMinutes) }
                Button("Always") { allow(.permanent) }
            }
        }
        .task(id: connection.ruleID) { isListed = connection.host != nil && repository.isOnBlocklist(connection) }
        .menuStyle(.button).fixedSize().disabled(settingsStore.editingLocked)
        .help(Text(verbatim: tr("Let %@ connect to %@", AppName.of(connection.processPath), connection.displayHost)))
    }
    private func allow(_ duration: VerdictDuration) {
        verdicts.allowBlocked(connection, duration: duration)
        simulation.refresh()
    }
}

/// The state of protection as one sentence, the switch that changes it, and the one choice that shapes every day: what happens to an app that
/// nobody has decided about yet.
struct ProtectionCard: View {
    @Environment(HomeModel.self) private var home
    @Environment(QuickControls.self) private var controls
    let repair: () -> Void
    var body: some View {
        @Bindable var controls = controls
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                ProtectionSymbol(size: Theme.FontSize.pt34).frame(width: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: home.headline).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text(verbatim: home.explanation).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .contentTransition(.opacity).motion(.quick, value: home.headline)
                Spacer(minLength: 16)
                if controls.protection.isBroken { Button("Fix It…", action: repair).buttonStyle(.borderedProminent).controlSize(.large) }
                Toggle("Protection", isOn: $controls.filterEnabled).toggleStyle(.switch).controlSize(.large).labelsHidden()
                    .help("Turn all checking on or off")
            }
            .padding(Theme.Spacing.pt20)
            Divider()
            HStack(spacing: 14) {
                NewAppsPicker()
                Spacer(minLength: 12)
                ProfileMenu()
                BlockEverythingButton()
            }
            .padding(.horizontal, Theme.Spacing.pt20).padding(.vertical, Theme.Spacing.pt12)
        }
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
        .overlay { if controls.protection.isBroken { RoundedRectangle(cornerRadius: Theme.Radius.pt14).strokeBorder(Theme.deny.opacity(0.6)) } }
    }
}
