import SwiftUI
import PolicyCore

/// Every app that used the network on the left, and on the right what the chosen one may do and where it went. People think in apps, so this
/// page answers "what is this app doing, and may it?" without a rule in sight.
struct AppsView: View {
    @Environment(AppsScreenModel.self) private var apps
    @Environment(RuleRepository.self) private var repository
    @Binding var selection: String?
    var open: (MainDestination) -> Void
    @State private var filter = AppsFilter.all
    @State private var search = ""

    var body: some View {
        let all = apps.entries
        let shown = apps.visible(all, filter: filter, search: search)
        HSplitView {
            list(all: all, shown: shown).frame(minWidth: 270, idealWidth: 320, maxWidth: 420, maxHeight: .infinity)
            Group {
                if let path = selection, let entry = all.first(where: { $0.path == path }) {
                    AppDetailView(entry: entry, open: open).id(path)
                } else {
                    ContentUnavailableView(
                        "Choose an App", systemImage: "square.grid.2x2", description: Text("See where it connects, and decide what it may do."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Apps")
        .searchable(text: $search, placement: .toolbar, prompt: Text("Search apps and places"))
        .onAppear { apps.appeared() }.onDisappear { apps.disappeared() }
        .task(id: apps.token + (selection ?? "")) {
            await apps.keepFresh(showing: selection)
        }
        .errorAlert(Bindable(apps).problem)
    }

    private func list(all: [AppEntry], shown: [AppEntry]) -> some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $filter) { ForEach(AppsFilter.allCases) { Text(verbatim: $0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().padding(Theme.Spacing.pt10)
            Divider()
            List(shown, selection: $selection) { e in row(e).tag(e.path) }
                .listStyle(.inset)
                .overlay {
                    if all.isEmpty {
                        ContentUnavailableView(
                            "No Apps Yet", systemImage: "square.grid.2x2",
                            description: Text("Every app that connects shows up here, with the places it talks to."))
                    } else if shown.isEmpty {
                        ContentUnavailableView("No Matching Apps", systemImage: "magnifyingglass")
                    }
                }
        }
    }
    private func row(_ e: AppEntry) -> some View {
        HStack(spacing: 10) {
            AppIcon(path: e.path, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: e.name).lineLimit(1)
                Text(verbatim: tr("%lld places", count: e.places.count)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if let standing = apps.standings[e.path] {
                Image(systemName: standing.access.action.symbol).foregroundStyle(
                    standing.isDefault ? AnyShapeStyle(.tertiary) : AnyShapeStyle(standing.access.action.tint)
                )
                .help(Text(verbatim: standing.access.title)).accessibilityLabel(Text(verbatim: standing.access.title))
            }
        }
        .padding(.vertical, Theme.Spacing.pt3)
        .contextMenu {
            Button("Allow This App") { apps.setAccess(.allow, for: e.path) }
            Button("Ask About This App") { apps.setAccess(.ask, for: e.path) }
            Button("Block This App") { apps.setAccess(.block, for: e.path) }
        }
    }
}

/// One app: who it is, what it may do at a new place, and every place it talked to, each with its own answer.
struct AppDetailView: View {
    @Environment(AppsScreenModel.self) private var apps
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    let entry: AppEntry
    var open: (MainDestination) -> Void
    @State private var signature: CodeSignatureInfo?

    private var standing: AppStanding? { apps.standings[entry.path] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                access
                PageCard("Places") {
                    Text(verbatim: tr("%@ in total", ByteFormat.file(entry.bytes))).font(.callout).foregroundStyle(.secondary)
                } content: {
                    ForEach(entry.places.prefix(Self.placeLimit)) { place($0) }
                    if entry.places.count > Self.placeLimit {
                        Button("Show All in History") { open(.destinations) }.buttonStyle(.link)
                    }
                }
            }
            .padding(Theme.Spacing.pt24).frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
        .task { signature = await apps.readSignature(entry.path) }
    }
    /// More places than anyone reads in one go. The rest is in History, which has filters and sorting.
    private static let placeLimit = 200

    private var header: some View {
        HStack(spacing: 14) {
            AppIcon(path: entry.path, size: 56)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(verbatim: maker).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text(verbatim: tr("First seen %@", entry.firstSeen.formatted(.relative(presentation: .named)))).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)]) }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.path, forType: .string)
                }
                Button("Show Rules") { open(.rules(.all, search: entry.name)) }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("More about this app")
        }
    }
    private var maker: String {
        guard let signature else { return entry.kind.title }
        return signature.signerDescription
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("When this app connects").font(.headline)
                Spacer(minLength: 8)
                Picker("When this app connects", selection: Binding(get: { standing?.access }, set: { if let a = $0 { apps.setAccess(a, for: entry.path) } })) {
                    Text("Ask").tag(AppAccess?.some(.ask))
                    Text("Allow").tag(AppAccess?.some(.allow))
                    Text("Block").tag(AppAccess?.some(.block))
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(settingsStore.editingLocked || standing == nil)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if standing?.isDefault == false {
                    Button("Forget This Decision") { apps.setAccess(nil, for: entry.path) }.buttonStyle(.link).font(.callout)
                        .disabled(settingsStore.editingLocked).help("The choice for new apps applies again")
                }
            }
        }
        .padding(Theme.Spacing.pt16).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
    }
    /// Why the control stands where it stands, and whether single places differ.
    private var reason: String {
        guard let standing else { return tr("Reading your rules…") }
        let why =
            standing.isDefault
            ? (apps.subject(of: entry.path).isApple && standing.access == .allow && controls.operationMode != .silentAllow
                ? tr("Apps from Apple are allowed. You can change this in Settings.")
                : tr("You have not decided about this app, so the choice for new apps applies."))
            : tr("You decided this.")
        guard standing.exceptions > 0, standing.access != .block else { return why }
        return why + " " + tr("%lld places have their own rule.", count: standing.exceptions)
    }

    private func place(_ r: DestinationRecord) -> some View {
        let status = apps.placeStatuses[r.key]
        return HStack(spacing: 10) {
            Text(verbatim: r.country.map(DestinationsScreenModel.flag) ?? "").frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: r.destination).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(verbatim: DestinationsScreenModel.place(r) + " · " + r.lastSeen.formatted(.relative(presentation: .named))).font(.callout)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Menu {
                Button("Allow for This App") { apps.allow(r) }
                Button("Block for This App") { apps.block(r) }
                Divider()
                Button("Block for Every App") { apps.blockForEveryApp(r) }
            } label: {
                switch status?.kind {
                case .blocked?: AccessLabel(access: .block)
                case .allowed?: AccessLabel(access: .allow)
                default: standing.map { AccessLabel(access: $0.access) }
                }
            }
            .menuStyle(.button).fixedSize().disabled(settingsStore.editingLocked).help(Text(verbatim: status?.detail ?? ""))
        }
        .accessibilityElement(children: .contain)
    }
}
