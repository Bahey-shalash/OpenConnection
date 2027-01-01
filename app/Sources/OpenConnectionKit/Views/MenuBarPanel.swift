import SwiftUI
import PolicyCore

/// The panel under the menu bar item: is this Mac protected, does something wait, who is talking now, and what was just stopped. Everything
/// else is one click away in the window. The same view also runs in a window of its own for the shortcut and the menu command.
public struct MenuBarContent: View {
    @Environment(QuickControls.self) private var controls
    @Environment(HomeModel.self) private var home
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(TemporaryVerdicts.self) private var verdicts
    @Environment(Navigator.self) private var navigator
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(MenuBarModel.self) private var menuBar
    @Environment(\.dismiss) private var dismiss
    /// The line the arrow keys picked; Return opens it.
    @State private var selected: String?
    @FocusState private var focused: Bool
    /// Written every second while something counts down, and read there, so that it does.
    @State private var now = Date.distantPast
    /// The lines as they stood when the pointer came to them (`SteadyLines`).
    @State private var held: (apps: [MonitorRow], blocked: [MonitorConnection])?
    @State private var pointer = PointerWatch()
    /// The panel shows the first of each; the window has them all.
    private let shown = PanelLines(screenHeight: NSScreen.main?.frame.height ?? 1000)
    private static let markWidth: CGFloat = 34, markGap: CGFloat = 12
    /// Under the menu bar item, which closes it, and not in a window of its own.
    let isUnderItem: Bool
    public init(isUnderItem: Bool = false) { self.isUnderItem = isUnderItem }
    private var bits: Bool { settingsStore.settings.controlCenter.rateUnit == .bits }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            status
            needs
            // Without the service these would do nothing, and here is no room for that.
            if controls.canSwitch || controls.isReturning { choices.disabled(!controls.canSwitch).transition(.card) }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                talking
                blocked
            }
            // The gaps between the lines count too: the pointer crosses them on its way.
            .contentShape(Rectangle()).onHover { held = $0 ? (freshApps, freshBlocked) : nil }
            .background(PointerReader { [pointer] in pointer.isUnderPointer = $1 }.accessibilityHidden(true))
            .task(id: held == nil) {
                while held != nil, (try? await monitor.feed.clock.sleep(for: 1)) != nil {
                    if pointer.isUnderPointer?() != true { held = nil }
                }
            }
            temporary
            Divider()
            footer
        }
        .motion(.standard, value: arrangement)
        .padding(Theme.Spacing.pt14).frame(width: 340)
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.return) { openSelected() }
        .onAppear {
            focused = true
            selected = nil
            held = nil
            if !isUnderItem { navigator.panelCloser = { dismiss() } }
            monitor.feed.watch()
            monitor.recentApps.isWanted = true
            Task { await monitor.refresh() }
        }
        .onDisappear(perform: leave)
    }
    private func leave() {
        if !isUnderItem { navigator.panelCloser = nil }
        monitor.feed.unwatch()
        monitor.recentApps.isWanted = false
    }

    /// What the panel shows, without the figures: the panel makes room with a movement when a line comes or goes.
    private var arrangement: [String] {
        home.needs.prefix(shown.needs).map(\.id) + [
            controls.notice ?? verdicts.lastError ?? "", home.explanation, "\(controls.canSwitch || controls.isReturning)"
        ] + apps.map(\.id)
            + blockedLines.map(\.id) + verdicts.active.map { "\($0.id)" }
    }

    private var freshApps: [MonitorRow] { Array(monitor.topApps(now: repository.now).prefix(shown.apps)) }
    private var freshBlocked: [MonitorConnection] { home.blockedLately(limit: shown.blocked) }
    private var apps: [MonitorRow] { SteadyLines.shown(freshApps, held: held?.apps) }
    private var blockedLines: [MonitorConnection] { SteadyLines.shown(freshBlocked, held: held?.blocked) }

    // MARK: the keyboard

    /// What Return does on each line the arrows can reach, from top to bottom.
    private var lines: [(id: String, name: String, open: () -> Void)] {
        home.needs.prefix(shown.needs).map { need in ("need:" + need.id, need.title, { open(need) }) }
            + apps.map { row in
                ("app:" + row.id, row.subtitle.map(AppName.of) ?? row.title, { navigator.open(.apps(row.subtitle)) })
            }
            + blockedLines.map { c in
                ("blocked:" + c.id, AppName.of(c.processPath) + ", " + c.displayHost, { navigator.open(.apps(c.processPath)) })
            }
    }
    private func move(_ step: Int) -> KeyPress.Result {
        let lines = lines
        selected = PanelSelection.moved(selected, by: step, in: lines.map(\.id))
        if let name = lines.first(where: { $0.id == selected })?.name { SpokenNews.sayAtOnce(name) }
        return .handled
    }
    private func openSelected() -> KeyPress.Result {
        guard let line = lines.first(where: { $0.id == selected }) else { return .ignored }
        line.open()
        return .handled
    }
    private func open(_ need: HomeNeed) {
        if case .questions = need { navigator.answerNow(alerts) } else { navigator.open(need) }
    }

    // MARK: protection

    /// The octopus and the switch keep to the top, so the switch stays under the pointer that flipped it while the text below changes.
    private var status: some View {
        @Bindable var controls = controls
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Self.markGap) {
                OctopusMark().frame(width: Self.markWidth, height: Self.markWidth)
                VStack(alignment: .leading, spacing: 2) {
                    StateWord(home.headline).font(.headline).accessibilityAddTraits(.isHeader)
                        // The keyboard starts here, so VoiceOver reads the panel from its top. The arrow keys go to the panel around it.
                        .focusable().focused($focused).focusEffectDisabled()
                    Text(verbatim: home.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                NamedSwitch(tr("Protection"), isOn: $controls.filterEnabled).help("Turn all checking on or off").disabled(!controls.canSwitch)
                    .frame(height: 34)
            }
            if controls.protection.needsRepair {
                repairs.padding(.top, Theme.Spacing.pt8).padding(.leading, Self.markWidth + Self.markGap).transition(.card)
            }
            PauseChoice()
        }
    }

    /// Beside each other while both fit, which they do not in every language.
    private var repairs: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { repairButtons }
            VStack(alignment: .leading, spacing: 6) { repairButtons }
        }
    }
    @ViewBuilder private var repairButtons: some View {
        Button(controls.protection.repairTitle) { navigator.open(.status()) }.buttonStyle(.borderedProminent).fixedSize()
        if controls.isHeldClosed { LetEverythingThroughButton().fixedSize() }
    }

    /// What waits for the person. The panel shows the first things; the window has them all.
    @ViewBuilder private var needs: some View {
        ForEach(home.needs.prefix(shown.needs)) { need in
            strip(need.title, tint: need.isUrgent ? Theme.ask : .secondary, action: need.action) { open(need) }
                .panelRow(isSelected: selected == "need:" + need.id).transition(.card)
        }
        if home.needs.count > shown.needs { more(home.needs.count - shown.needs) { navigator.open(.home) } }
        if let problem = controls.notice ?? verdicts.lastError {
            DismissibleProblem(problem) {
                controls.notice = nil
                verdicts.lastError = nil
            }
        }
    }
    /// The rest of a list, which has its place in the window.
    private func more(_ count: Int, open: @escaping () -> Void) -> some View {
        Button(tr("%lld more…", count: count), action: open).buttonStyle(.link).font(.callout).transition(.card)
    }
    private func strip(_ text: String, tint: Color, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: text).font(.callout.weight(.medium)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(tr(action), action: perform).controlSize(.small).fixedSize().named(tr(action), for: text)
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt8)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 8) {
            NewAppsPicker(stacked: true)
            // Side by side only while both show their whole name; a profile can have a long one.
            ViewThatFits(in: .horizontal) {
                HStack {
                    ProfileMenu()
                    if !repository.profiles.isEmpty { Spacer(minLength: Theme.Spacing.pt8) }
                    BlockEverythingButton()
                }
                VStack(alignment: .leading, spacing: 8) {
                    ProfileMenu()
                    BlockEverythingButton()
                }
            }
        }
    }

    // MARK: who is talking

    private var talking: some View {
        let apps = apps
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                heading("Last 5 Minutes")
                Spacer(minLength: 8)
                if let rate = menuBar.rate {
                    let (sent, received) = (ByteFormat.string(rate.sent, bits: bits), ByteFormat.string(rate.received, bits: bits))
                    Text(verbatim: "↑ " + sent + "/s  ↓ " + received + "/s").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel(Text(verbatim: tr("Sending %@ and receiving %@ per second", sent, received)))
                }
            }
            if apps.isEmpty { EmptyRow("No app used the network in the last 5 minutes.") }
            ForEach(apps) { app($0).transition(.card) }
        }
    }
    private func app(_ row: MonitorRow) -> some View {
        let block = row.program.flatMap(verdicts.block)
        return PanelAppRow(
            row: row, bits: bits, isBlocked: block != nil, isSelected: selected == "app:" + row.id,
            open: { navigator.open(.apps(row.subtitle)) }
        ) {
            Group {
                if let block {
                    Button("End Block") { end(block.id) }
                } else if let path = row.program {
                    Button("Block for 5 Minutes") { deny(path, monitor.recentConnections(of: row)) }
                }
            }.disabled(settingsStore.editingLocked)
        }
        .motion(.standard, value: block?.id)
    }
    private func deny(_ path: String, _ connections: [MonitorConnection]) {
        let said = tr("Blocked %@.", AppName.of(path))
        let made = history.perform(tr("Block for 5 Minutes"), saying: said) { verdicts.denyTemporarily(processPath: path, connections: connections) }
        // What does not hold is said in the panel's notice; the strip must not say the opposite.
        if !made, history.said?.text == said { history.hush() }
    }
    private func end(_ id: String) {
        history.perform(tr("End"), saying: tr("The usual rules apply again")) { verdicts.cancel(id) }
    }

    // MARK: blocked and temporary

    @ViewBuilder private var blocked: some View {
        let list = blockedLines
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    heading("Blocked Lately")
                    Spacer(minLength: 8)
                    Button("Show All") { navigator.open(.activity, narrowing: home.narrowToBlocked) }.buttonStyle(.link).font(.callout)
                        .accessibilityLabel(Text(verbatim: tr("Show All") + ", " + tr("Blocked Lately")))
                }
                ForEach(list) { c in
                    HStack(spacing: 8) {
                        AppAndPlace(path: c.processPath, place: c.displayHost, size: 22)
                        Spacer(minLength: 8)
                        AllowMenu(connection: c).controlSize(.small)
                    }
                    .carries(.site(c.displayHost)).panelRow(isSelected: selected == "blocked:" + c.id).transition(.card)
                }
            }
            .transition(.card)
        }
    }
    /// Answers with an end: what they do and how long they still last.
    @ViewBuilder private var temporary: some View {
        let list = verdicts.active
        if !list.isEmpty {
            let time = max(now, repository.now)
            VStack(alignment: .leading, spacing: 8) {
                heading("For Now")
                ForEach(list.prefix(shown.answers)) { v in
                    HStack(spacing: 8) {
                        VerdictGlyph(action: v.action, size: 14).accessibilityHidden(true)
                        Text(verbatim: (v.action == .deny ? tr("Blocked") : tr("Allowed")) + " · " + v.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(verbatim: Self.countdown(v.remaining(at: time))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Button("End") { end(v.id) }.controlSize(.small).help("The usual rules apply again").disabled(settingsStore.editingLocked)
                            .named(tr("End"), for: v.title)
                    }
                    .transition(.card)
                }
                if list.count > shown.answers { more(list.count - shown.answers) { navigator.open(.rules(.temporary)) } }
            }
            .transition(.card)
            // The section, and with it the ticking, goes with the last thing that has an end.
            .task {
                while (try? await monitor.feed.clock.sleep(for: 1)) != nil { now = monitor.feed.clock.now() }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Open App") { navigator.open(.main) }.help("Opens the window where you left it")
            Spacer(minLength: 0)
            Button("Settings…") { navigator.openSettings() }.keyboardShortcut(",")
            Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q").help("Closes this app. Your rules keep working.")
        }
    }
    private func heading(_ text: String) -> some View { Text(verbatim: tr(text)).font(.headline).accessibilityAddTraits(.isHeader) }
    private static func countdown(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

/// An app that is talking now. What can be done with it is in its menu, its context menu and its accessibility actions.
private struct PanelAppRow<Actions: View>: View {
    let row: MonitorRow
    let bits: Bool
    let isBlocked: Bool
    let isSelected: Bool
    let open: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var isHovered = false
    @FocusState private var menuFocused: Bool

    private var name: String { row.subtitle.map(AppName.of) ?? row.title }
    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                figures.contentShape(Rectangle())
            }
            .buttonStyle(PressableRow()).help("Show this app and the sites it talks to").accessibilityActions { actions() }
            Menu {
                actions()
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().shownOnHover(isHovered, hasFocus: isSelected || menuFocused)
            .focused($menuFocused).accessibilityLabel(Text(verbatim: tr("More for %@", name)))
        }
        .carries(.app(row.subtitle ?? "")).panelRow(isSelected: isSelected).contextMenu { actions() }.onHover { isHovered = $0 }
    }
    private var figures: some View {
        HStack(spacing: 10) {
            AppIcon(path: row.subtitle ?? "", size: 22)
            Text(verbatim: name).lineLimit(1)
            Spacer(minLength: 8)
            if isBlocked {
                Label("Blocked", systemImage: "hand.raised.fill").font(.callout.weight(.medium)).foregroundStyle(Theme.deny).transition(.card)
            } else {
                Text(verbatim: ByteFormat.string(row.total, bits: bits)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

extension View {
    /// Marks the line of the panel that the pointer is on or the arrow keys picked.
    fileprivate func panelRow(isSelected: Bool) -> some View { modifier(PanelRow(isSelected: isSelected)) }
}

private struct PanelRow: ViewModifier {
    let isSelected: Bool
    @State private var isHovered = false
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.pt6).fill(Color.primary.opacity(isSelected ? 0.12 : isHovered ? 0.05 : 0))
                    .padding(.horizontal, -Theme.Spacing.pt6).padding(.vertical, -Theme.Spacing.pt3)
            }
            .motion(.quick, value: isHovered).motion(.quick, value: isSelected).onHover { isHovered = $0 }
    }
}

/// The octopus as it looks in the menu bar, in the colour of the state.
struct OctopusMark: View {
    @Environment(QuickControls.self) private var controls
    @Environment(MenuBarModel.self) private var menuBar
    var body: some View {
        let pose = menuBar.look.status.face
        ZStack { OctopusShape(pose: pose).id(pose).transition(.opacity) }
            .foregroundStyle(controls.showsBlocked ? Theme.deny : controls.protection.tint).motion(.quick, value: pose).accessibilityHidden(true)
    }
}

/// The shield, or the hand while everything is blocked, in the colour of the state.
struct ProtectionSymbol: View {
    @Environment(QuickControls.self) private var controls
    let size: CGFloat
    var body: some View {
        let blocking = controls.showsBlocked
        let symbol = blocking ? "hand.raised.fill" : controls.protection.symbol
        Image(systemName: symbol).font(.system(size: size, weight: .semibold)).contentTransition(.symbolEffect(.replace))
            .foregroundStyle(blocking ? Theme.deny : controls.protection.tint).motion(.standard, value: symbol).accessibilityHidden(true)
    }
}
