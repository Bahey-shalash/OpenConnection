import SwiftUI
import PolicyCore

/// What nobody on this Mac may talk to: the lists other people keep, the sites added here, and what they stopped. The Mac's "no-no list".
struct BlockingView: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ActivationModel.self) private var activation
    @Environment(QuickControls.self) private var controls
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    var open: (MainDestination) -> Void
    var addList: (_ name: String, _ url: String) -> Void
    @State private var page = BlockingPageState()
    @State private var addingException = false
    @FocusState private var focusedRow: String?

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView { columns }
                .alive()
                .takes(
                    "Add as a List", accepting: [], isOff: settingsStore.editingLocked,
                    address: AddressDrop(matches: ListAddress.isList, take: { addList("", $0.absoluteString) }), { _ in }
                )
                .task(id: page.lit) {
                    guard let first = page.lit.sorted().first else { return }
                    // A list that was just added is still moving to its place. In the middle it is seen wherever it ends up.
                    Motion.run(.standard) { scroll.scrollTo(first, anchor: first.hasPrefix("list:") ? .center : nil) }
                    guard await Linger.onNewRow() else { return }
                    Motion.run(.standard) { page.lit = [] }
                }
        }
        .navigationTitle("Blocking")
        .errorAlert(Bindable(page).problem)
        .sheet(isPresented: $addingException) { AllowedSiteSheet() }
        .whileSeen({ monitor.feed.watch() }, stop: { monitor.feed.unwatch() })
    }

    private var columns: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            if let notice = mirror.status.listNotice(groupName: repository.groupName) { Banner(text: notice).transition(.strip) }
            HStack(alignment: .top, spacing: 22) {
                BlockingListsCard(page: page, open: open, addList: addList).frame(maxWidth: .infinity)
                VStack(spacing: 22) {
                    BlockedSitesCard(page: page, focusedRow: $focusedRow, addList: addList)
                    AllowedSitesCard(page: page, focusedRow: $focusedRow) { addingException = true }
                    StoppedSitesCard()
                }
                .frame(maxWidth: .infinity).onePart()
            }
        }
        .motion(.standard, value: arrangement)
        .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.wide).frame(maxWidth: .infinity)
    }

    /// What stands on the page. A row that comes or goes is seen moving; the figures in the rows are not part of it.
    private var arrangement: [String] {
        repository.blocklists.map(\.id) + repository.myBlockedRules.map(\.id) + repository.allowedSites.map { "allowed:" + $0.name }
            + [String(proxyRuns)] + mirror.status.listsOff
    }

    private var proxyRuns: Bool { activation.shownState(.dnsProxy, protection: controls.protection).isActive }

    // MARK: the day in one line

    private var header: some View {
        let on = settingsStore.settings.dns.dnsBlocking
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: headline).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Text(
                    verbatim: controls.listsApply
                        ? tr("Ads, trackers and sites on these lists are blocked for every app on this Mac.")
                        : tr("These lists block nothing now, because connections are not checked.")
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if on, !proxyRuns {
                HStack(spacing: 8) {
                    Label("Some sites can still get through, because one part of OpenConnection is not running.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.ask)
                    Spacer(minLength: 8)
                    Button("Fix It…") { open(.status(.components)) }.named(tr("Fix It…"), for: tr("DNS proxy"))
                }
                .font(.callout)
            }
        }
        .padding(Theme.Spacing.pt20).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
    }
    private var headline: String {
        monitor.feed.hasData ? tr("%lld connections blocked in the last 24 hours", count: monitor.feed.daily.denied) : tr("Blocking")
    }
}
