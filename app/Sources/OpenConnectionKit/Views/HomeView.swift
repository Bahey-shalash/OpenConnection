import SwiftUI
import PolicyCore

/// The first page: is this Mac protected, does anything need an answer, and where did the Mac connect. In that order, because that is the
/// order in which people ask.
///
/// Each card with live numbers is a view of its own, so that a new number lays out one card and not the whole page with its map.
struct HomeView: View {
    @Environment(Navigator.self) private var navigator
    @Environment(HomeModel.self) private var home
    @Environment(MonitorScreenModel.self) private var monitor
    var open: (MainDestination) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ProtectionCard(repair: { open(.status(.components)) })
                needs
                unusual
                HomeMapCard(open: open)
                HStack(alignment: .top, spacing: 22) {
                    HomeBlockedCard(open: open)
                    HomeRecentCard(open: open)
                }
            }
            .motion(.standard, value: home.needs).motion(.standard, value: home.unusual.map(\.process))
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.wide).frame(maxWidth: .infinity)
        }
        .alive().navigationTitle("Home")
        .whileSeen({ monitor.feed.watch() }, stop: { monitor.feed.unwatch() })
        .task {
            monitor.mapOnHome = true
            defer { monitor.mapOnHome = false }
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
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            Button(tr(n.action)) { navigator.open(n) }.fixedSize().named(tr(n.action), for: n.title)
        }
        .accessibilityElement(children: .contain)
    }
    private static func symbol(_ n: HomeNeed) -> String {
        switch n {
        case .questions: "questionmark.bubble.fill"
        case .listFailed: "arrow.triangle.2.circlepath"
        case .listsOff: "hand.raised.slash"
        case .changeMissing: "clock.arrow.circlepath"
        case .historyStopped: "clock.badge.exclamationmark"
        case .newNetwork: "network"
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
                        AppAndPlace(path: program.process, place: tr("%lld sites it never talked to before", count: program.newServerCount))
                            .carries(.app(program.process)).contextMenu { AppMenu(path: program.process, open: open) }
                        Spacer(minLength: 8)
                        Button("Look") { open(.apps(program.process)) }.named(tr("Look"), for: AppName.of(program.process))
                    }
                }
            }
            .transition(.card)
        }
    }
}

// MARK: the map

private struct HomeMapCard: View {
    let open: (MainDestination) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Where Your Mac Connects").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                HomeDaySummary()
            }
            ZStack(alignment: .topTrailing) {
                GeoMapView(preview: true)
                    // A picture of the map: a click anywhere on it opens the real one. "Open Map" says the same to the keyboard and VoiceOver.
                    .overlay { Color.clear.contentShape(Rectangle()).onTapGesture { open(.activity) }.pointerStyle(.link).accessibilityHidden(true) }
                Button {
                    open(.activity)
                } label: {
                    Label("Open Map", systemImage: "arrow.up.left.and.arrow.down.right").font(.body.weight(.medium))
                        .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt7).contentShape(Capsule())
                }
                // Its own ground, like the map's other controls: place names can lie right under it.
                .buttonStyle(.plain).background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
                .padding(Theme.Spacing.pt12)
                // The map is dark in both appearances, so what lies on it is too.
                .environment(\.colorScheme, .dark)
            }
            .frame(height: 320)
        }
    }
}

/// The day in numbers. Apart from the map under it, which has nothing to do with a new number.
private struct HomeDaySummary: View {
    @Environment(HomeModel.self) private var home
    var body: some View {
        Text(verbatim: home.daySummary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
    }
}

// MARK: blocked and recent

private struct HomeBlockedCard: View {
    @Environment(HomeModel.self) private var home
    @Environment(Navigator.self) private var navigator
    @Environment(TemporaryVerdicts.self) private var verdicts
    let open: (MainDestination) -> Void
    @State private var held: [MonitorConnection]?
    var body: some View {
        let fresh = home.blockedLately(limit: 5)
        let blocked = SteadyLines.shown(fresh, held: held)
        return PageCard("Blocked Lately") {
            Button("Show All") { navigator.open(.activity, narrowing: home.narrowToBlocked) }.buttonStyle(.link)
                .accessibilityLabel(Text(verbatim: tr("Show All") + ", " + tr("Blocked Lately")))
                .help("Everything blocked in the last 24 hours, on the Map")
        } content: {
            if blocked.isEmpty { NothingBlockedRow() }
            ForEach(blocked) { c in
                HStack(spacing: 8) {
                    AppAndPlace(path: c.processPath, place: c.displayHost)
                        .carries(.site(c.displayHost))
                        .contextMenu {
                            SiteMenu([SiteTarget(host: c.displayHost, app: c.processPath, ruleID: c.ruleID)]) {
                                Divider()
                                AppMenu(path: c.processPath, open: open)
                            }
                        }
                    Spacer(minLength: 8)
                    WhyButton(connection: c)
                    AllowMenu(connection: c)
                }
                .transition(.card)
            }
            if let problem = verdicts.lastError { DismissibleProblem(problem) { verdicts.lastError = nil } }
        }
        .motion(.standard, value: blocked.map(\.id)).holds($held, as: fresh).frame(maxWidth: .infinity)
    }
}

/// New apps when there are any, else the busiest ones: a new app is the more useful thing to notice.
private struct HomeRecentCard: View {
    @Environment(AppsScreenModel.self) private var apps
    let open: (MainDestination) -> Void
    @State private var held: [AppEntry]?
    var body: some View {
        let new = Array(apps.newApps().prefix(5))
        let fresh = new.isEmpty ? Array(apps.entries.prefix(5)) : new
        let list = SteadyLines.shown(fresh, held: held)
        return PageCard(new.isEmpty ? "Active Apps" : "New Apps Today") {
            Button("Show All") { open(.apps()) }.buttonStyle(.link)
                .accessibilityLabel(Text(verbatim: tr("Show All") + ", " + (new.isEmpty ? tr("Active Apps") : tr("New Apps Today"))))
        } content: {
            if list.isEmpty, !apps.isAwaitingPlaces { EmptyRow("Apps show up here as soon as they connect.") }
            ForEach(list) { e in
                Button {
                    open(.apps(e.path))
                } label: {
                    HStack(spacing: 8) {
                        AppAndPlace(path: e.path, place: tr("%lld sites", count: e.places.count))
                        Spacer(minLength: 8)
                        Text(verbatim: e.lastSeen.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableRow()).carries(.app(e.path)).contextMenu { AppMenu(path: e.path, open: open) }.transition(.card)
            }
        }
        .motion(.standard, value: list.map(\.path)).holds($held, as: fresh).frame(maxWidth: .infinity)
    }
}

/// What a right-click on an app of Home offers: dragging it elsewhere has its menu too.
private struct AppMenu: View {
    let path: String
    let open: (MainDestination) -> Void
    var body: some View {
        Button("Show App") { open(.apps(path)) }
        Button("Copy Path") { copy(path) }
    }
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// "Allow" on something that was blocked: for a moment, or for good. Once allowed it says so, and for how long, with the way to end it.
struct AllowMenu: View {
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ChangeHistory.self) private var history
    let connection: MonitorConnection
    @State private var isListed = false
    /// Clicked here just now: the word turns from "Allow" into what it did.
    @State private var justAllowed = false
    /// Written when the minutes that are left change, and read below, so that they count down and "End" leaves in time.
    @State private var now = Date.distantPast

    var body: some View {
        let allowance = verdicts.allowance(for: connection, listed: isListed)
        Group {
            if let allowance {
                HStack(spacing: 8) {
                    AllowedWord(arrives: justAllowed, minutes: allowance.minutesLeft(at: max(now, repository.now)))
                    Button("End") { end(allowance) }.help("The usual rules apply again").disabled(settingsStore.editingLocked)
                        .named(tr("End"), for: connection.displayHost)
                }
                .transition(.opacity)
                // Only while something with an end is shown.
                .task(id: allowance.deadline) {
                    while let wait = allowance.untilNextMinute(at: repository.now) {
                        guard (try? await monitor.feed.clock.sleep(for: wait)) != nil else { return }
                        now = repository.now
                    }
                }
            } else {
                menu.transition(.opacity)
            }
        }
        .motion(.standard, value: allowance == nil)
        .task(id: connection.ruleID) { isListed = connection.host != nil && repository.isOnBlocklist(connection) }
    }
    private var menu: some View {
        Menu("Allow") {
            // The lists hold for every app, so an exception from them does too. The menu says so before the click.
            Section(isListed ? tr("For Every App, Because a List Blocks It") : tr("For This App")) {
                Button("For 5 Minutes") { allow(.fiveMinutes) }
                Button("Always") { allow(.permanent) }
            }
        }
        .menuStyle(.button).fixedSize().disabled(settingsStore.editingLocked)
        .accessibilityLabel(Text(verbatim: tr("Allow %@", connection.displayHost)))
        .help(Text(verbatim: tr("Let %@ connect to %@", AppName.of(connection.processPath), connection.displayHost)))
    }
    private func allow(_ duration: VerdictDuration) {
        justAllowed = true
        let said = tr("Allowed %@.", connection.displayHost)
        let made = history.perform(tr("Allow"), saying: said) { verdicts.allowBlocked(connection, duration: duration) }
        if !made, history.said?.text == said { history.hush() }
    }
    private func end(_ allowance: Allowance) {
        justAllowed = false
        history.perform(tr("End"), saying: tr("The usual rules apply again")) { verdicts.end(allowance) }
    }
}

/// "Allowed · 5 min". Right after the click the word starts as "Allow" and turns into it; the minutes count as numbers do.
private struct AllowedWord: View {
    let arrives: Bool
    let minutes: Int?
    @State private var arrived = false
    var body: some View {
        HStack(spacing: 4) {
            MorphingText(arrives && !arrived ? tr("Allow") : tr("Allowed"))
            if let minutes { Text(verbatim: "· " + tr("%lld min", minutes)).monospacedDigit().contentTransition(.numericText(countsDown: true)) }
        }
        .font(.callout.weight(.medium)).foregroundStyle(Theme.allow).motion(.word, value: arrived).motion(.quick, value: minutes)
        .onAppear { arrived = true }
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
                    MorphingText(home.headline).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text(verbatim: home.explanation).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
                .motion(.word, value: home.headline)
                Spacer(minLength: 16)
                if controls.isHeldClosed { LetEverythingThroughButton().controlSize(.large) }
                if controls.protection.isBroken { Button(controls.protection.repairTitle, action: repair).buttonStyle(.borderedProminent).controlSize(.large) }
                NamedSwitch(tr("Protection"), isOn: $controls.filterEnabled).controlSize(.large)
                    .help("Turn all checking on or off").disabled(!controls.canSwitch)
            }
            .padding(Theme.Spacing.pt20)
            // Under the row and not in it: the switch stays where it was clicked.
            PauseChoice().padding(.leading, Theme.Spacing.pt20 + 64).padding(.bottom, controls.protection == .off ? Theme.Spacing.pt20 : 0)
                .padding(.top, controls.protection == .off ? -Theme.Spacing.pt14 : 0)
            Divider()
            HStack(spacing: 14) {
                NewAppsPicker()
                Spacer(minLength: 12)
                ProfileMenu()
                BlockEverythingButton()
            }
            .disabled(!controls.canSwitch)
            .padding(.horizontal, Theme.Spacing.pt20).padding(.vertical, Theme.Spacing.pt12)
        }
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
        .overlay { if controls.protection.isAlarm { RoundedRectangle(cornerRadius: Theme.Radius.pt14).strokeBorder(Theme.deny.opacity(0.6)) } }
    }
}
