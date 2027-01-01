import SwiftUI
import PolicyCore

/// Every app that used the network on the left, and on the right what the chosen one may do and where it went. People think in apps, so this
/// page answers "what is this app doing, and may it?" without a rule in sight.
struct AppsView: View {
    @Environment(AppsScreenModel.self) private var apps
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @Binding var selection: String?
    var open: (MainDestination) -> Void
    @State private var addingApp = false
    @State private var pointerOnList = false
    @FocusState private var searching: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        let all = apps.entries
        let shown = apps.listed
        HSplitView {
            list(all: all, shown: shown).frame(minWidth: 270, idealWidth: 320, maxWidth: 420, maxHeight: .infinity).focusSection()
            Group {
                if let path = selection, let entry = all.first(where: { $0.path == path }) {
                    AppDetailView(entry: entry, open: open)
                } else if apps.isAwaitingPlaces {
                    // The chosen app may be among those that are read again after the page was away.
                    Color.clear
                } else {
                    ContentUnavailableView(
                        "Choose an App", systemImage: "square.grid.2x2", description: Text("See where it connects, and decide what it may do."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity).focusSection()
        }
        .navigationTitle("Apps")
        .searchable(text: Bindable(apps).search, placement: .toolbar, prompt: Text("Search apps and sites"))
        .searchFocused($searching)
        .onSubmit(of: .search) {
            if let first = shown.first { selection = first.path }
            listFocused = true
        }
        .findShortcut($searching)
        .fileImporter(isPresented: $addingApp, allowedContentTypes: [.applicationBundle]) { result in
            if case .success(let url) = result { add(url.path) }
        }
        .whileSeen({ apps.appeared() }, stop: { apps.disappeared() })
        .onAppear {
            if selection == nil { selection = apps.selected }
        }
        .modifier(StillWhileAimedAt(holding: pointerOnList || selection != nil, rows: shown.map(\.id), left: { pointerOnList = false }))
        .onChange(of: selection, initial: true) { _, new in if let new { apps.selected = new } }
        // The strip's words change with every undo, so the standings are read again at once.
        .task(id: apps.token + (selection ?? "") + String(history.said?.id ?? 0)) {
            await apps.keepFresh(showing: selection)
        }
        .errorAlert(Bindable(apps).problem)
    }

    private func add(_ app: String) {
        guard let path = apps.show(app: app) else { return }
        // The app that was just brought in takes its place in the order, not the end of the held one.
        apps.hold(false)
        Motion.run(.lively) { selection = path }
    }

    private func list(all: [AppEntry], shown: [AppEntry]) -> some View {
        VStack(spacing: 0) {
            listBar
            Divider()
            ScrollViewReader { scroll in
                List(shown, selection: $selection) { e in row(e).tag(e.path) }
                    .listStyle(.inset).accessibilityLabel("Apps").focused($listFocused).alive()
                    .onHover { pointerOnList = $0 }
                    .onAppear { if let selection { scroll.scrollTo(selection) } }
                    .onChange(of: selection) { _, new in if let new { scroll.scrollTo(new) } }
                    .onChange(of: apps.isAwaitingPlaces) { _, waits in
                        // A turn later the list has its rows.
                        if !waits, let selection { Task { scroll.scrollTo(selection) } }
                    }
                    .replaced(when: shown.isEmpty) {
                        if all.isEmpty {
                            if !apps.isAwaitingPlaces {
                                ContentUnavailableView(
                                    "No Apps Yet", systemImage: "square.grid.2x2",
                                    description: Text("Every app that connects shows up here, with the sites it talks to."))
                            }
                        } else {
                            ContentUnavailableView("No Matching Apps", systemImage: "magnifyingglass")
                        }
                    }
            }
            if let note = apps.cutNote {
                Divider()
                Text(verbatim: note).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Spacing.pt10)
            }
        }
        // Its own rows are in it already: taking one back would only clear the search and the filter.
        .takes("Show This App", accepting: [.app], own: .app, cornerRadius: Theme.Radius.pt6) { items in
            items.compactMap(\.app).forEach(add)
        }
    }
    /// Which apps the list shows, and in which order.
    private var listBar: some View {
        HStack(spacing: 8) {
            SegmentedChoice("Show", selection: Bindable(apps).filter, options: AppsFilter.allCases.map { ($0, $0.title) })
            Menu {
                Picker("Sort By", selection: Bindable(apps).sort) { ForEach(AppsSort.allCases) { Text(verbatim: $0.title).tag($0) } }
                    .pickerStyle(.inline)
                Divider()
                Button("Add App…") { addingApp = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Sort the list or add an app")
            .accessibilityLabel("Sort the list or add an app")
        }
        .padding(Theme.Spacing.pt10)
    }
    private func row(_ e: AppEntry) -> some View {
        HStack(spacing: 10) {
            AppIcon(path: e.path, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: e.name).lineLimit(1).help(e.path)
                Text(verbatim: e.places.isEmpty ? tr("Has not connected yet") : tr("%lld sites", count: e.places.count)).font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if let standing = apps.standings[e.path] {
                standingMark(standing)
            }
        }
        .padding(.vertical, Theme.Spacing.pt3)
        .rowCarries(from: .app) { .app(e.path) }
        .contextMenu {
            Group {
                Button("Allow This App") { set(.allow, for: e.path) }
                Button("Ask About This App") { set(.ask, for: e.path) }
                Button("Block This App") { set(.block, for: e.path) }
            }
            .disabled(settingsStore.editingLocked)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: e.path)]) }
            Button("Copy Path") { Pasteboard.copy(e.path) }
            Button("Show Rules") { open(.rules(.all, search: e.name)) }
        }
    }
    /// What the app may do. The word says that nobody decided this, which the paler tint alone would not.
    private func standingMark(_ standing: AppStanding) -> some View {
        let spoken = standing.isDefault ? "\(standing.access.title), \(tr("Default"))" : standing.access.title
        return HStack(spacing: 4) {
            if standing.isDefault { Text("Default").font(.caption).foregroundStyle(.secondary) }
            Image(systemName: standing.access.action.symbol)
                .foregroundStyle(standing.isDefault ? AnyShapeStyle(.tertiary) : AnyShapeStyle(standing.access.action.tint))
                .contentTransition(.symbolEffect(.replace)).motion(.quick, value: standing.access)
        }
        .help(Text(verbatim: spoken)).readsAs(spoken)
    }
    private func set(_ access: AppAccess, for path: String) {
        history.perform(tr("Change App Access")) { apps.setAccess(access, for: path) }
    }
}

/// Nothing moves while the pointer is on the list or an app is picked. Leaving the page lets the order follow again.
private struct StillWhileAimedAt: ViewModifier {
    @Environment(AppsScreenModel.self) private var apps
    let holding: Bool
    let rows: [String]
    let left: () -> Void

    func body(content: Content) -> some View {
        content
            .onDisappear {
                left()
                apps.hold(false)
            }
            .onChange(of: holding, initial: true) { _, holds in apps.hold(holds) }
            // Held again after the search, the filter or the order was changed, and once the list has its rows.
            .onChange(of: rows) { if holding { apps.hold(true) } }
    }
}

/// Text put where Command-V finds it.
enum Pasteboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// One app: who it is, what it may do at a new place, and every place it talked to, each with its own answer.
struct AppDetailView: View {
    @Environment(AppsScreenModel.self) private var apps
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @Environment(Navigator.self) private var navigator
    @Environment(DestinationsScreenModel.self) private var destinations
    let entry: AppEntry
    var open: (MainDestination) -> Void
    @State private var read: (path: String, signature: CodeSignatureInfo?)?
    private var signature: CodeSignatureInfo? { read?.path == entry.path ? read?.signature : nil }

    private var standing: AppStanding? { apps.standings[entry.path] }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    access
                    changes
                    PageCard("Sites", lazy: true) {
                        Text(verbatim: tr("%@ in total", ByteFormat.file(entry.bytes))).font(.callout).foregroundStyle(.secondary)
                    } content: {
                        if entry.places.isEmpty { EmptyRow("It has not connected anywhere yet. What you choose above holds when it does.") }
                        ForEach(entry.places.prefix(Self.placeLimit)) { place($0) }
                        if entry.places.count > Self.placeLimit {
                            Button("Show All in History") { destinations.showInHistory(site: "", app: entry.path) }.buttonStyle(.link)
                        }
                    }
                }
                .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity).id("top")
            }
            .alive()
            .onChange(of: entry.path) { scroll.scrollTo("top", anchor: .top) }
        }
        .task(id: entry.path) { read = (entry.path, await apps.readSignature(entry.path)) }
        .task(id: entry.path) { await apps.readChanges(sinceUpdateOf: entry.path) }
    }
    /// What the app does differently since its latest update. A new place is a fact, not a warning, and the card says so.
    @ViewBuilder private var changes: some View {
        if let news = apps.sinceUpdate, news.process == entry.path, let update = news.updates.last {
            PageCard("New Since the Last Update") {
                Text(verbatim: Self.day(update)).font(.callout).foregroundStyle(.secondary)
            } content: {
                if news.newServers.isEmpty {
                    EmptyRow("It talks to the same sites as before.")
                } else {
                    EmptyRow("Sites it did not talk to before. That is common after an update and does not mean that something is wrong.")
                }
                ForEach(news.newServers.prefix(Self.newPlaceLimit), id: \.name) { server in
                    HStack {
                        Text(verbatim: server.name).lineLimit(1).truncationMode(.middle).help(server.name)
                        Spacer(minLength: 8)
                        Text(verbatim: tr("since %@", Self.day(server.firstSeen))).font(.callout).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle()).carries(.site(server.name))
                    .contextMenu { SiteMenu(host: server.name, app: entry.path) }
                }
                if news.newServerCount > Self.newPlaceLimit {
                    Text(verbatim: tr("%lld more sites", count: news.newServerCount - Self.newPlaceLimit)).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
    private static let newPlaceLimit = 10
    private static func day(_ seconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .omitted)
    }
    /// More places than anyone reads in one go. The rest is in History, which has filters and sorting.
    private static let placeLimit = 200

    private var header: some View {
        HStack(spacing: 14) {
            AppIcon(path: entry.path, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(verbatim: maker).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if !entry.places.isEmpty {
                    Text(verbatim: tr("First seen %@", entry.firstSeen.formatted(.relative(presentation: .named)))).font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            // Three lines of one card: read apart, the menu beside them came before the last.
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Menu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)]) }
                Button("Copy Path") { Pasteboard.copy(entry.path) }
                Button("Show Rules") { open(.rules(.all, search: entry.name)) }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("More about this app")
        }
    }
    private var maker: String {
        let maker = signature?.signerDescription ?? entry.kind.title
        return AppName.fileBehindPlainName(entry.path).map { "\(maker) · \($0)" } ?? maker
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 10) {
            // In the smallest window both do not fit beside each other.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    accessTitle
                    Spacer(minLength: 8)
                    accessChoice
                }
                VStack(alignment: .leading, spacing: 10) {
                    accessTitle
                    accessChoice
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if allowedAsApple { Button("Change in Settings…") { navigator.showSettings(.general) }.buttonStyle(.link).font(.callout) }
                if standing?.isDefault == false {
                    Button("Forget This Decision") { set(nil) }.buttonStyle(.link).font(.callout)
                        .disabled(settingsStore.editingLocked).help("The choice for apps without a rule applies again")
                }
            }
        }
        .padding(Theme.Spacing.pt16).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
    }
    private var accessTitle: some View {
        HStack(spacing: 12) {
            Text("When this app connects").font(.headline).accessibilityAddTraits(.isHeader)
            if let access = standing?.access {
                HStack(spacing: 4) {
                    Image(systemName: access.action.symbol).contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
                    MorphingText(access.title)
                }
                .font(.callout.weight(.medium)).foregroundStyle(access.action.tint).motion(.word, value: access.title)
            }
        }
    }
    private var accessChoice: some View {
        SegmentedChoice(
            "When this app connects", selection: Binding(get: { standing?.access }, set: { if let a = $0 { set(a) } }),
            options: [(.ask, tr("Ask")), (.allow, tr("Allow")), (.block, tr("Block"))]
        )
        .fixedSize().disabled(settingsStore.editingLocked || standing == nil)
    }
    /// Nobody decided about it, and it is allowed because Apple made it, which is a setting.
    private var allowedAsApple: Bool {
        standing?.isDefault == true && standing?.access == .allow && controls.operationMode != .silentAllow && apps.subject(of: entry.path).isApple
    }
    /// Why the control stands where it stands, and whether single places differ.
    private var reason: String {
        guard let standing else { return tr("Reading your rules…") }
        let why =
            standing.isDefault
            ? (allowedAsApple
                ? tr("Apps from Apple are allowed.")
                : tr("You have not decided about this app, so the choice for apps without a rule applies."))
            : tr("You decided this.")
        guard standing.exceptions > 0, standing.access != .block else { return why }
        return why + " " + tr("%lld sites have their own rule.", count: standing.exceptions)
    }

    private func set(_ access: AppAccess?) {
        history.perform(tr("Change App Access")) { apps.setAccess(access, for: entry.path) }
    }

    private func place(_ r: DestinationRecord) -> some View {
        let status = apps.placeStatuses[r.key]
        let withApp = standing?.stopsWholeApp(status?.kind) == true
        let origin = r.country?.isEmpty == false ? [DestinationsScreenModel.place(r)] : []
        let facts = origin + [r.lastSeen.formatted(.relative(presentation: .named))]
        return HStack(spacing: 10) {
            Text(verbatim: r.country.map(DestinationsScreenModel.flag) ?? "").frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.destination).lineLimit(1).truncationMode(.middle).help(r.destination)
                // Never cut: the last words say why the site is stopped.
                Text(verbatim: (facts + (withApp ? [tr("stopped with the whole app")] : [])).joined(separator: " · ")).font(.callout)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            // The word stands beside the menu and not in it: a menu's button cannot show letters that move.
            if let access = placeAccess(status?.kind) {
                HStack(spacing: 4) {
                    Image(systemName: access.action.symbol).contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
                    MorphingText(access.title)
                }
                .foregroundStyle(access.action.tint).motion(.word, value: access.title).help(Text(verbatim: status?.detail ?? ""))
            }
            Menu("Change") { placeActions(r, withApp: withApp) }
                .fixedSize().disabled(settingsStore.editingLocked).named(tr("Change"), for: r.destination)
        }
        .contentShape(Rectangle()).carries(.site(r.destination))
        .contextMenu {
            Button("Copy") { Pasteboard.copy(r.destination) }
            Divider()
            placeActions(r, withApp: withApp).disabled(settingsStore.editingLocked)
        }
        .accessibilityElement(children: .contain)
    }
    private func placeAccess(_ kind: DestinationStatus.Kind?) -> AppAccess? {
        switch kind {
        case .blocked?: .block
        case .allowed?: .allow
        default: standing?.access
        }
    }
    @ViewBuilder private func placeActions(_ r: DestinationRecord, withApp: Bool) -> some View {
        if withApp {
            // A rule for one place would change nothing while the whole app is blocked, so none is offered.
            Text("The whole app is blocked.")
            Button("Let the App Connect") { set(.allow) }
        } else {
            Button("Allow for This App") { history.perform(tr("Allow")) { apps.allow(r) } }
            Button("Block for This App") { history.perform(tr("Block")) { apps.block(r) } }
            if apps.decision(on: r) != nil {
                Button("Forget This Decision") { history.perform(tr("Forget This Decision")) { apps.forget(r) } }
            }
        }
        Divider()
        Button("Block for Every App") { apps.blockForEveryApp(r, history: history) }
    }
}
