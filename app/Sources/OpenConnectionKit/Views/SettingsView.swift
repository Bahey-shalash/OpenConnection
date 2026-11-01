import SwiftUI
import UniformTypeIdentifiers
import PolicyCore
import PolicyWire

/// The settings window: a toolbar of panes (icon + label), each pane a centered form. Layout follows the reference screenshots
/// (20-settings-*); the symbols and colors are ours. Hot keys live in the Control Center and Monitor panes.
public struct SettingsView: View {
    @Environment(Navigator.self) private var navigator
    public var body: some View {
        TabView(selection: Binding(get: { navigator.settingsPane == .hotKeys ? .controlCenter : navigator.settingsPane }, set: { navigator.settingsPane = $0 }))
        {
            GeneralPane().tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsPane.general)
            ControlCenterPane().tabItem { Label("Control Center", systemImage: "menubar.rectangle") }.tag(SettingsPane.controlCenter)
            AlertPane().tabItem { Label("Alert", systemImage: "bell.badge") }.tag(SettingsPane.alert)
            MonitorPane().tabItem { Label("Monitor", systemImage: "chart.xyaxis.line") }.tag(SettingsPane.monitor)
            ProfilesPane().tabItem { Label("Profiles", systemImage: "person.crop.square") }.tag(SettingsPane.profiles)
            SecurityPane().tabItem { Label("Security", systemImage: "lock") }.tag(SettingsPane.security)
            DNSPane().tabItem { Label("DNS", systemImage: "lock.shield") }.tag(SettingsPane.dns)
            NotificationsPane().tabItem { Label("Notifications", systemImage: "bell") }.tag(SettingsPane.notifications)
            UpdatePane().tabItem { Label("Update", systemImage: "arrow.down.circle") }.tag(SettingsPane.update)
            AdvancedPane().tabItem { Label("Advanced", systemImage: "gearshape.2") }.tag(SettingsPane.advanced)
        }
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: tr(text)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

// MARK: building blocks (private to the settings window)

private enum Pane {
    static let width: CGFloat = 800
    static let column: CGFloat = 720
}

/// Pane frame: fixed window width, a scrolling centered column, and the "settings editing is off" banner above it.
private struct PaneScaffold<Content: View>: View {
    @Environment(SettingsStore.self) private var settingsStore
    let height: CGFloat
    var locked = true
    @ViewBuilder let content: () -> Content
    var body: some View {
        let editable = !locked || settingsStore.settings.security.allowSettingsEditing
        VStack(spacing: 0) {
            if !editable { Banner(text: "Settings editing is turned off in Security. Re-enable it there.").padding([.horizontal, .top], 16) }
            ScrollView {
                content().frame(maxWidth: Pane.column, alignment: .leading).padding(.horizontal, 24).padding(.vertical, 24).frame(maxWidth: .infinity)
            }
            .disabled(!editable)
        }
        .frame(width: Pane.width, height: height)
    }
}

/// A row that has no label: its content sits in the control column of the grid (a checkbox, a button).
private struct IndentRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Color.clear.frame(width: 0, height: 0)
            content().frame(maxWidth: 420, alignment: .leading)
        }
    }
}

/// Checkbox with an explanation underneath.
private struct CheckBlock: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: $isOn) { Text(verbatim: tr(title)) }.toggleStyle(.checkbox)
            if let detail {
                Text(verbatim: tr(detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
private struct CheckRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View { IndentRow { CheckBlock(title, detail: detail, isOn: $isOn) } }
}

/// Big on/off switch with its state word, as in the General and DNS panes.
private struct OnOffSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 10) {
            Toggle(tr(title), isOn: $isOn).labelsHidden().toggleStyle(.switch)
            Text(verbatim: tr(isOn ? "On" : "Off")).font(.headline).foregroundStyle(isOn ? Color.accentColor : Color.secondary)
        }
    }
}

/// Titled group: a heading and a rounded panel whose rows are separated by hairlines.
private struct CardSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(verbatim: tr(title)).font(.headline).foregroundStyle(.secondary).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content()) { subviews in
                    ForEach(subviews.indices, id: \.self) { i in
                        if i > 0 { Divider() }
                        subviews[i].padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        }
    }
}

/// Small colored dot and a word ("Active").
private struct StatusDot: View {
    let text: String
    var tint: Color = .green
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(verbatim: tr(text)).foregroundStyle(.secondary)
        }
    }
}

private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 16) { content() }.frame(maxWidth: .infinity)
}

// MARK: General

struct GeneralPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(QuickControls.self) private var controls
    @Environment(ActivationModel.self) private var activation
    @Environment(Navigator.self) private var navigator
    @Environment(RuleRepository.self) private var repository
    @State private var reviewingApps = false
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 680) {
            grid {
                if let problem = repository.lastError { Banner(text: problem, tint: .red) }
                SettingsRow(
                    label: "Network Filter",
                    detail: controls.filterEnabled
                        ? "Network connections are filtered according to the set of rules." : "No rules are applied while the filter is off."
                ) {
                    OnOffSwitch(title: "Network Filter", isOn: Binding(get: { controls.filterEnabled }, set: { controls.filterEnabled = $0 }))
                }
                SettingsRow(label: "Filter status") {
                    // The filter needs its extension and the policy service; the DNS proxy is separate (names, encrypted DNS).
                    if activation.state(.filterExtension).isActive && activation.state(.policyDaemon).isActive {
                        StatusDot(text: "Running")
                    } else {
                        StatusDot(text: "Not installed or not active", tint: .secondary)
                    }
                }
                SettingsRow(label: "Without a decision", detail: Self.failModeDetail(store.settings.general.filterFailMode)) {
                    Picker("Without a decision", selection: $store.settings.general.filterFailMode) {
                        Text(verbatim: tr("Allow the connection")).tag(FilterFailMode.allow)
                        Text(verbatim: tr("Block only when overloaded")).tag(FilterFailMode.denyOnOverload)
                        Text(verbatim: tr("Block the connection")).tag(FilterFailMode.denyAll)
                    }.labelsHidden().fixedSize()
                }
                Divider()
                SettingsRow(
                    label: "Operation Mode", detail: controls.operationMode.detail + " " + String(localized: "Blocklists stay effective in every mode.")
                ) {
                    HStack(spacing: 8) {
                        VerdictGlyph(action: Self.verdict(controls.operationMode))
                        Picker("Operation Mode", selection: Binding(get: { controls.operationMode }, set: { controls.operationMode = $0 })) {
                            ForEach([OperationMode.interactive, .silentAllow, .silentDeny], id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                }
                Divider()
                CheckRow(
                    title: "Allow Apple programs automatically",
                    detail: "Programs signed by Apple connect without asking when no rule covers them. Deny rules and blocklists still apply.",
                    isOn: $store.settings.general.allowApplePrograms)
                CheckRow(
                    title: "Block All Traffic", detail: "Every new connection is denied until you turn this off. Loopback and OpenConnection keep working.",
                    isOn: Binding(get: { controls.blockAllTraffic }, set: { controls.blockAllTraffic = $0 }))
                SettingsRow(
                    label: "Installed Apps", detail: "Adds an allow rule for each signed app you pick from Applications, so they do not ask one by one."
                ) {
                    Button("Allow Apps Already Installed…") { reviewingApps = true }.disabled(store.editingLocked)
                }
                Divider()
                CheckRow(title: "Show status in menu bar", isOn: $store.settings.general.showMenuBarExtra)
                SettingsRow(label: "Help") {
                    Button("Show Welcome Tour…") {
                        navigator.open(.welcome)
                    }
                }
            }
        }
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
    /// The trade-off of each fail mode (owner decision 1): what passes while the service cannot decide, and what that costs.
    private static func failModeDetail(_ mode: FilterFailMode) -> String {
        switch mode {
        case .denyOnOverload:
            "Connections beyond the 256 already waiting for a decision are blocked, so no program can get past the filter by opening many at "
                + "once. While the service is down or too slow, connections still pass."
        case .denyAll:
            "Every connection no decision reaches is blocked, including all traffic while the service is down. Takes effect once the "
                + "filter has heard from the service."
        case .allow, .unknown:
            "While the service is down, too slow or overloaded, connections pass unchecked. Nothing stops working, but a program that "
                + "opens hundreds of connections at once gets the rest through."
        }
    }
    private static func verdict(_ m: OperationMode) -> Action {
        switch m {
        case .interactive: .ask
        case .silentAllow: .allow
        case .silentDeny: .deny
        }
    }
}

// MARK: Control Center

struct ControlCenterPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 560) {
            grid {
                SettingsRow(label: "Menu Bar Icon") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(selection: $store.settings.controlCenter.menuBarStyle) {
                            Text("Traffic rates with meters").tag(MenuBarStyle.rates)
                            Text("Shield symbol").tag(MenuBarStyle.symbol)
                        } label: {
                            Label(tr("Show"), systemImage: "menubar.rectangle")
                        }.pickerStyle(.radioGroup)
                        if store.settings.controlCenter.menuBarStyle == .symbol {
                            Toggle(isOn: $store.settings.controlCenter.numericRates) { Label(tr("Show numeric traffic rate"), systemImage: "speedometer") }
                        }
                        Toggle(isOn: $store.settings.controlCenter.flashOnBlocked) {
                            Label(tr("Flash when a connection is blocked"), systemImage: "bolt.horizontal.circle")
                        }
                        Toggle(isOn: $store.settings.controlCenter.inactivityWarning) {
                            Label(tr("Show a warning sign when the filter is off"), systemImage: "exclamationmark.triangle")
                        }
                        Toggle(isOn: $store.settings.controlCenter.silentModeSymbol) {
                            Label(tr("Show a symbol in silent modes"), systemImage: "checkmark.circle")
                        }
                    }.toggleStyle(.checkbox)
                }
                Divider()
                SettingsRow(label: "Traffic rate unit", detail: "Traffic rates are shown in the menu bar, in Control Center and in the Network Monitor.") {
                    Picker("Traffic rate unit", selection: $store.settings.controlCenter.rateUnit) {
                        Text("Bytes per second").tag(RateUnit.bytes)
                        Text("Bits per second").tag(RateUnit.bits)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                SettingsRow(label: "Show traffic rates above chart") {
                    Picker("Show traffic rates above chart", selection: $store.settings.controlCenter.ratesAboveChart) {
                        ForEach(RatesDisplay.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                SettingsRow(label: "Traffic meter") {
                    Picker("Traffic meter", selection: $store.settings.controlCenter.meterStyle) {
                        Text("History of the last five minutes").tag(MeterStyle.history)
                        Text("Current rate").tag(MeterStyle.rate)
                    }.labelsHidden().fixedSize()
                }
                CheckRow(title: "Expand Recently Denied", isOn: $store.settings.controlCenter.recentlyDeniedExpanded)
                Divider()
                ControlCenterHotKeyRow()
            }
        }
    }
}

// MARK: Alert

struct AlertPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        let timeoutOn = store.settings.alert.timeoutEnabled
        PaneScaffold(height: 700) {
            grid {
                SettingsRow(label: "Port and protocol", detail: "Press D in an alert to reveal port and protocol choices.") {
                    Picker("Port and protocol", selection: $store.settings.alert.portDetail) { ForEach(PortDetail.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                }
                CheckRow(title: "Always show port and protocol choices", isOn: $store.settings.alert.alwaysShowPortDetails)
                Divider()
                GridRow {
                    Color.clear
                    Text("Defaults for new alerts").font(.headline)
                }
                SettingsRow(label: "Effective") {
                    Picker("Effective", selection: $store.settings.alert.defaultLifetime) {
                        ForEach(Array(LifetimeOption.settingsGroups.enumerated()), id: \.offset) { index, group in
                            if index > 0 { Divider() }
                            ForEach(group) { Text($0.appTitle).tag($0) }
                        }
                    }.labelsHidden().fixedSize()
                }
                SettingsRow(label: "Affects") {
                    Picker("Affects", selection: $store.settings.alert.defaultScope) { ForEach(AlertScopeKind.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize()
                }
                CheckRow(title: "Limit new rules to the active profile", isOn: $store.settings.alert.restrictToActiveProfile)
                Divider()
                CheckRow(
                    title: "Answer automatically after a delay", detail: "An automatic answer applies to the single connection and saves no rule.",
                    isOn: $store.settings.alert.timeoutEnabled)
                SettingsRow(label: "Then") {
                    Picker("Then", selection: $store.settings.alert.timeoutAction) {
                        Text("Allow").tag(TimeoutAction.allow)
                        Text("Deny").tag(TimeoutAction.deny)
                        Text("Cancel the alert").tag(TimeoutAction.cancel)
                    }
                    .labelsHidden().fixedSize().disabled(!timeoutOn)
                }
                SettingsRow(label: "Delay") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(get: { Double(store.settings.alert.timeoutSeconds) }, set: { store.settings.alert.timeoutSeconds = Int($0) }),
                            in: 5...300, step: 5
                        ).frame(width: 240).accessibilityLabel(Text("Delay"))
                        Text("\(store.settings.alert.timeoutSeconds) seconds").monospacedDigit().foregroundStyle(.secondary)
                    }.disabled(!timeoutOn)
                }
                Divider()
                CheckRow(
                    title: "Confirm with Return and Escape",
                    detail: store.settings.alert.confirmWithReturnAndEscape ? "Return allows, Escape denies." : "Only ⌘-Return allows and ⌥-Return denies.",
                    isOn: $store.settings.alert.confirmWithReturnAndEscape)
                CheckRow(title: "Warn before denying", isOn: $store.settings.alert.warnOnDeny)
            }
        }
    }
}

// MARK: Monitor

struct MonitorPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DestinationLog.self) private var destinations
    @State private var newRange = ""
    @State private var confirmClearDestinations = false
    @State private var destinationsMessage: String?
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 760) {
            VStack(alignment: .leading, spacing: 24) {
                grid {
                    SettingsRow(label: "Group connections") {
                        Picker("Group connections", selection: $store.settings.monitor.hierarchy) {
                            ForEach(MonitorHierarchy.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Time range") {
                        Picker("Time range", selection: $store.settings.monitor.range) { ForEach(MonitorRange.allCases) { Text($0.title).tag($0) } }
                            .labelsHidden().fixedSize()
                    }
                    SettingsRow(
                        label: "Whose connections",
                        detail:
                            "The all-users view needs an administrator and “Hide my connections from other users” turned off. Otherwise the "
                            + "service sends only your own connections."
                    ) {
                        Picker("Whose connections", selection: $store.settings.monitor.userScope) {
                            ForEach(MonitorUserScope.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Refresh") {
                        Stepper(value: $store.settings.monitor.refreshSeconds, in: 1...60) {
                            Text("Refresh every \(store.settings.monitor.refreshSeconds) seconds").monospacedDigit()
                        }.fixedSize()
                    }
                    Divider()
                    MonitorHotKeyRow()
                    Divider()
                    CheckRow(title: "Include local network traffic", isOn: $store.settings.monitor.includeLocalNetwork)
                    CheckRow(title: "Keep the monitor above other windows", isOn: $store.settings.monitor.floatOnTop)
                }
                historySection
                destinationsSection
                rangeEditor
            }
        }
        .confirmationDialog("Clear the destination list?", isPresented: $confirmClearDestinations, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                destinations.clearAndSave()
                destinationsMessage = tr("The destination list was cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This forgets every recorded row and empties destinations.csv. Programs are recorded again from now on, and connections still in the \
                monitor's history can reappear. Your rules are not touched.
                """
            )
        }
    }
    private var historySection: some View {
        @Bindable var store = settingsStore
        return CardSection("Connection History") {
            VStack(alignment: .leading, spacing: 4) {
                OnOffSwitch(title: "Record connection history", isOn: $store.settings.monitor.recordHistory)
                Text(
                    """
                    Keeps which program connected to which server, for the monitor, the map and the destination list. Off: nothing that names a \
                    program or a server is saved, destinations.csv included, and the monitor shows live connections only until the next restart. \
                    The traffic totals and each rule's last use are still kept, and what was recorded before stays.
                    """
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var destinationsSection: some View {
        @Bindable var store = settingsStore
        let log = destinations
        return CardSection("Destinations") {
            VStack(alignment: .leading, spacing: 4) {
                OnOffSwitch(title: "Record destinations", isOn: $store.settings.monitor.recordDestinations)
                Text(
                    """
                    Keeps one row for every program and server it connected to in a CSV file that any spreadsheet opens: first and last time seen, \
                    connections, data and the verdict. Review it in the Destinations list, where you can block servers for every program. Nothing leaves \
                    this Mac.
                    """
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("File location").font(.callout).foregroundStyle(.secondary)
                Text(verbatim: log.displayPath).font(.body.monospaced()).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                if let problem = log.lastError {
                    Text(verbatim: problem).font(.callout).foregroundStyle(.red)
                } else if log.fileExists, let saved = log.lastSaved {
                    Text(verbatim: String(format: tr("%d rows, last written %@"), log.records.count, saved.formatted(date: .omitted, time: .standard))).font(
                        .callout
                    ).foregroundStyle(.secondary)
                } else {
                    Text(
                        verbatim: String(format: tr("%d rows"), log.records.count)
                            + (log.fileExists ? "" : " · " + tr("The file is written once a connection has been recorded."))
                    ).font(.callout).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button("Show in Finder") {
                        if !log.showInFinder() {
                            destinationsMessage = tr("There is no destinations file yet. It is written once a connection has been recorded.")
                        }
                    }
                    Button(tr(DestinationLog.spreadsheetURL != nil ? "Open in Numbers" : "Open in Default App")) {
                        if !log.openInSpreadsheet() {
                            destinationsMessage = tr("There is no destinations file yet. It is written once a connection has been recorded.")
                        }
                    }
                    .disabled(!log.fileExists)
                    Button("Clear…", role: .destructive) { confirmClearDestinations = true }.disabled(log.records.isEmpty && !log.fileExists)
                }
                if let destinationsMessage { Text(verbatim: destinationsMessage).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
    private var rangeEditor: some View {
        @Bindable var store = settingsStore
        let valid = AppSettings.validRange(newRange)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Additional IP ranges in the local network").font(.headline).foregroundStyle(.secondary).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                if store.settings.monitor.additionalLocalRanges.isEmpty { Text("No additional ranges.").foregroundStyle(.secondary).padding(.vertical, 9) }
                ForEach(store.settings.monitor.additionalLocalRanges, id: \.self) { range in
                    HStack {
                        Text(verbatim: range).font(.body.monospaced())
                        Spacer()
                        Button {
                            store.settings.monitor.additionalLocalRanges.removeAll { $0 == range }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(range)"))
                    }.padding(.vertical, 6)
                    Divider()
                }
                HStack {
                    TextField("For example 10.8.0.0/16", text: $newRange).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("Add", action: add).disabled(!valid)
                }.padding(.vertical, 9)
                if !newRange.isEmpty && !valid { Text("Invalid address range.").font(.caption).foregroundStyle(.red).padding(.bottom, 8) }
            }
            .padding(.horizontal, 12).frame(maxWidth: 560, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            Note("Addresses in these ranges count as local network. The service checks each entry when it is saved and re-evaluates waiting alerts.").padding(
                .leading, 4)
        }
    }
    private func add() {
        let t = newRange.trimmingCharacters(in: .whitespaces)
        if AppSettings.validRange(t), !settingsStore.settings.monitor.additionalLocalRanges.contains(t) {
            settingsStore.settings.monitor.additionalLocalRanges.append(t)
            newRange = ""
        }
    }
}

// MARK: Profiles (automatic switching)

struct ProfilesPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ProfileController.self) private var profiles
    @Environment(RuleRepository.self) private var repository
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var store = settingsStore
        let on = store.settings.profiles.automaticSwitching
        PaneScaffold(height: 700) {
            VStack(alignment: .leading, spacing: 24) {
                grid {
                    CheckRow(
                        title: "Switch profiles when the network changes",
                        detail: "When joining a known network, its associated profile is activated automatically.",
                        isOn: $store.settings.profiles.automaticSwitching)
                    SettingsRow(label: "When joining an unknown network") {
                        Picker("When joining an unknown network", selection: $store.settings.profiles.unknownNetwork) {
                            Text("Ask").tag(UnknownNetworkAction.ask)
                            Text("Deactivate the active profile").tag(UnknownNetworkAction.deactivate)
                            Text("Do nothing").tag(UnknownNetworkAction.nothing)
                            Text("Activate a profile").tag(UnknownNetworkAction.activate)
                        }.labelsHidden().fixedSize().disabled(!on)
                    }
                    if store.settings.profiles.unknownNetwork == .activate {
                        SettingsRow(label: "Profile") {
                            Picker("Profile", selection: $store.settings.profiles.unknownNetworkProfileID) {
                                Text("None").tag(String?.none)
                                ForEach(repository.profiles, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
                            }.labelsHidden().fixedSize().disabled(!on)
                        }
                    }
                    CheckRow(
                        title: "Save geolocations of networks",
                        detail: "Remembers where a network was, for the map.",
                        isOn: $store.settings.profiles.saveGeolocations)
                    CheckRow(
                        title: "Distinguish OpenVPN remote servers",
                        detail:
                            "When on, the app tries to detect the hostname of an OpenVPN remote, so each remote can have its own profile. When "
                            + "off, all OpenVPN remotes count as one network.",
                        isOn: $store.settings.profiles.distinguishOpenVPNRemotes)
                    IndentRow {
                        Note(
                            mirror.isRemote
                                ? "Wi-Fi names need Location Services. The service switches profiles when its network discovery reports a change."
                                : "Not connected to the service: switching happens only when a network adapter reports a change.")
                    }
                }
                if let q = profiles.networkQuestion {
                    CardSection("Unknown network") {
                        Text("Joined an unknown network" + (q.wifiSSID.map { ": \($0)" } ?? "") + ". Which profile should apply?")
                        ForEach(repository.profiles, id: \.id) { p in
                            Button("Activate \(p.name) and remember") { try? profiles.answerNetworkQuestion(profileID: p.id, remember: true) }
                        }
                        Button("Deactivate profile") { try? profiles.answerNetworkQuestion(profileID: nil, remember: false) }
                    }
                }
                CardSection("Network") { NetworkStatusSection() }
                CardSection("Profiles") {
                    if repository.profiles.isEmpty { Note("No profiles yet. Create one with Add in the rules window.") }
                    ForEach(repository.profiles, id: \.id) { p in LabeledContent(p.name, value: "\(p.networks.count) network(s) · \(p.mode.title)") }
                }
            }
        }
    }
}

struct NetworkStatusSection: View {
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    var body: some View {
        let s = settingsStore.settings.profiles
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Automatic switching", value: tr(s.automaticSwitching ? "On" : "Off"))
            if let n = mirror.status.networkStatus, let snap = n.snapshot {
                LabeledContent(
                    "Network",
                    value: snap.satisfied
                        ? [snap.interfaceKind?.rawValue, snap.ssid.map { "“\($0)”" }, snap.interfaceName].compactMap { $0 }.joined(separator: " · ")
                        : String(localized: "No usable connection"))
                if let g = snap.gateway { LabeledContent("Gateway", value: g) }
                if let id = n.matchedProfileID { LabeledContent("Matched profile", value: repository.profiles.first { $0.id == id }?.name ?? id) }
                if let o = n.outcome { LabeledContent("Last decision", value: NetworkOutcomeText.text(o)) }
                if let at = n.switchedAt { LabeledContent("Switched", value: at.formatted(date: .abbreviated, time: .shortened)) }
            } else {
                Note(mirror.isRemote ? "The service has not reported a network yet." : "Network status comes from the policy service.")
            }
            LabeledContent(
                "Active profile",
                value: controls.activeProfileName + (mirror.status.activeProfileState.map { " (\(ActiveProfileText.source($0.source)))" } ?? ""))
            if mirror.status.activeProfileState?.persisted == false {
                Text("The service could not save the active profile; it applies until the next restart.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}
enum NetworkOutcomeText {
    static func text(_ o: NetworkSwitchOutcome) -> String {
        switch o {
        case .switched: "Switched to the matching profile"
        case .unchanged: "The matching profile was already active"
        case .noMatch: "No profile matches this network"
        case .unknownNetworkProfile: "Applied the profile chosen for unknown networks"
        case .disabled: "Automatic switching is off"
        case .offline: "No usable connection"
        }
    }
}
enum ActiveProfileText {
    static func source(_ s: ActiveProfileSource) -> String {
        switch s {
        case .startup: "at start"
        case .restored: "restored"
        case .manual: "chosen by you"
        case .automatic: "switched automatically"
        }
    }
}

// MARK: Security

struct SecurityPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 760, locked: false) {
            VStack(alignment: .leading, spacing: 22) {
                if !mirror.isRemote {
                    Banner(
                        text:
                            "These settings are enforced by the policy service. While it is not connected, only the rule, profile and settings "
                            + "locks in this app apply.",
                        tint: .orange)
                }
                if let m = mirror.syncMessage { Banner(text: m) }
                CardSection("Editing") {
                    CheckBlock(
                        "Allow rule editing", detail: "With this off, rules, groups and blocklists cannot be created, changed or deleted in this app.",
                        isOn: $store.settings.security.allowRuleEditing)
                    CheckBlock(
                        "Allow profile switching", detail: "With this off, the menu bar and profile controls cannot change the active profile.",
                        isOn: $store.settings.security.allowProfileSwitching)
                    CheckBlock(
                        "Allow settings editing", detail: "With this off, the other settings panes are read-only here.",
                        isOn: $store.settings.security.allowSettingsEditing)
                    CheckBlock(
                        "Allow global rule editing",
                        detail:
                            "Rules that apply to every user, groups, online lists and whole-configuration imports need an administrator unless "
                            + "this is on. Without it, a standard user may change only their own rules that belong to no group.",
                        isOn: $store.settings.security.allowGlobalRuleEditing)
                }
                CardSection("Automation") {
                    CheckBlock(
                        "Allow access via Terminal", detail: "Changes sent from a program started by a terminal are refused unless this is on.",
                        isOn: $store.settings.security.allowTerminalAccess)
                    CheckBlock(
                        "Allow GUI scripting access",
                        detail: "Changes sent from a script host are refused unless this is on. Both checks go by the program's path, not its signature.",
                        isOn: $store.settings.security.allowGUIScripting)
                }
                CardSection("Privacy and verification") {
                    CheckBlock(
                        "Hide my connections from other users", detail: "When on, even an administrator's monitor shows only their own connections.",
                        isOn: $store.settings.security.hideConnectionsFromOtherUsers)
                    CheckBlock(
                        "Verify server names asserted by processes",
                        detail:
                            "Asserted names are never treated as verified names by the policy engine. This toggle only controls whether the alert "
                            + "warns about unverified names. The service does not read it.",
                        isOn: $store.settings.security.verifyAssertedNames)
                    VStack(alignment: .leading, spacing: 8) {
                        CheckBlock("Verify the filter against the service's decisions", isOn: $store.settings.security.filterVerification)
                        FilterVerificationSection().padding(.leading, 22)
                    }
                }
                CardSection("Remembered program signatures") { CodeRequirementsSection() }
            }
        }
    }
}

struct FilterVerificationSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let v = mirror.status.filterVerification {
                LabeledContent("Reports checked", value: "\(v.reportsChecked)")
                LabeledContent("Mismatches", value: "\(v.mismatchCount)")
                if let a = v.availability {
                    LabeledContent("Connections without a decision", value: "\(a.withoutDecision)")
                    LabeledContent("At a full queue (overload)", value: "\(a.overloaded)")
                    LabeledContent("Blocked without a decision", value: "\(a.denied)")
                }
                if v.mismatchCount > 0 {
                    Banner(
                        text:
                            "The filter reported verdicts that differ from the service's decisions. A mismatch does not stop anything; it is "
                            + "evidence to look at."
                    )
                }
                ForEach(Array(v.recent.enumerated()), id: \.offset) { _, m in
                    Text(
                        """
                        \(m.at.formatted(date: .omitted, time: .standard)) · \(FilterVerificationText.kind(m.kind)) · decided \
                        \(m.decided?.rawValue ?? "nothing"), reported \(m.reported.rawValue)
                        """
                    ).font(.caption).foregroundStyle(.secondary)
                }
                if !v.enabled { Text("Checking is off.").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text(mirror.isRemote ? "No verification report yet." : "Available when the policy service is connected.").font(.caption).foregroundStyle(
                    .secondary)
            }
        }
    }
}
enum FilterVerificationText {
    static func kind(_ k: FilterMismatchKind) -> String {
        switch k {
        case .allowedWithoutAllowDecision: "allow reported without an allow decision"
        case .deniedAllowedFlow: "deny reported for an allowed flow"
        case .unknownFlow: "report for a flow the service never admitted"
        }
    }
}

struct CodeRequirementsSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var removing: CodeRequirementRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !mirror.isRemote {
                Note("The policy service keeps the signature of each program it has seen. Connect it to see the list.")
            } else {
                if mirror.status.codeRequirements.isEmpty { Note("No program has been remembered yet.") }
                ForEach(mirror.status.codeRequirements, id: \.key) { r in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((r.path as NSString).lastPathComponent).font(.body.bold())
                            Text(r.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text(
                                [IdentityText.kind(r.signatureKind), r.teamIdentifier.map { "Team \($0)" }, r.identifier].compactMap { $0 }.joined(
                                    separator: " · ") + (r.acceptedModifications > 0 ? " · " + tr("accepted changes") + " \(r.acceptedModifications)" : "")
                            ).font(.caption)
                            Text(tr("Remembered") + " " + r.updatedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(
                                .secondary)
                        }
                        Spacer()
                        Button("Remove…", role: .destructive) { removing = r }
                    }
                }
                HStack {
                    Button("Refresh") { Task { await mirror.refreshCodeRequirements() } }
                    Spacer()
                }
                Note("Removing one stops the identity check for that program. It is checked again the next time a rule is made for it.")
            }
        }
        .confirmationDialog(
            "Remove the remembered signature?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let r = removing { Task { await mirror.removeCodeRequirement(key: r.key) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text(removing.map { ($0.path as NSString).lastPathComponent } ?? "")
        }
    }
}

// MARK: DNS

struct DNSPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(DNSTestRunner.self) private var dnsTest
    @Environment(RuleRepository.self) private var repository
    @Environment(\.openWindow) private var openWindow
    @State private var showExceptionSheet = false
    var body: some View {
        @Bindable var store = settingsStore
        let dns = store.settings.dns
        let encrypting = dns.isEncrypting(activeProfileID: repository.activeProfileID)
        PaneScaffold(height: 720) {
            VStack(alignment: .leading, spacing: 22) {
                grid {
                    SettingsRow(
                        label: "DNS Encryption",
                        detail: dns.enabled
                            ? (encrypting
                                ? "Lookups use the resolvers below once the DNS proxy is active."
                                : "Not encrypting: the primary resolver is incomplete, or DNS encryption is disabled in the active profile.")
                            : "Lookups are not encrypted."
                    ) {
                        OnOffSwitch(title: "DNS Encryption", isOn: $store.settings.dns.enabled)
                    }
                    if !activation.state(.dnsProxy).isActive {
                        IndentRow {
                            Note("The DNS proxy is not running. Turn it on under Install and Activate; these settings are saved and apply once it runs.")
                        }
                    }
                    IndentRow {
                        HStack {
                            Button("Open Dashboard…") { openWindow(.dnsDashboard) }
                            Button("Open Log…") { openWindow(.dnsLog) }
                        }
                    }
                    SettingsRow(
                        label: "DNS Blocking",
                        detail:
                            "Like Pi-hole, on this Mac: names on active blocklists and domain deny rules get 0.0.0.0 instead of an address, for "
                            + "every program. A domain allow rule keeps a name resolving. Needs the DNS proxy."
                    ) {
                        OnOffSwitch(title: "DNS Blocking", isOn: $store.settings.dns.dnsBlocking)
                    }
                }
                CardSection("Primary Resolver") {
                    ResolverEditor(choice: $store.settings.dns.primary, number: 1, status: encrypting ? ("Active", .green) : ("Inactive", .secondary))
                }
                CardSection("Secondary Resolver") {
                    Toggle(
                        "Use a secondary resolver",
                        isOn: Binding(
                            get: { store.settings.dns.secondary != nil },
                            set: { store.settings.dns.secondary = $0 ? DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .tls) : nil })
                    ).toggleStyle(.checkbox)
                    if store.settings.dns.secondary != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            ResolverEditor(
                                choice: Binding(get: { store.settings.dns.secondary ?? DNSResolverChoice() }, set: { store.settings.dns.secondary = $0 }),
                                number: 2, status: encrypting ? ("Idle", .green) : ("Inactive", .secondary))
                            Note("Used when the primary fails or takes longer than 200 ms.")
                        }
                    }
                }
                CardSection("Exceptions") {
                    if store.settings.dns.exceptions.isEmpty { Note("No exceptions.") }
                    ForEach(store.settings.dns.exceptions) { e in
                        HStack(spacing: 8) {
                            Text(verbatim: e.domain).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(verbatim: e.plainServer.isEmpty ? String(localized: "System DNS") : e.plainServer).foregroundStyle(.secondary).lineLimit(1)
                            PillBadge(
                                text: e.profileID.flatMap { id in repository.profiles.first { $0.id == id }?.name }
                                    ?? tr(e.profileID == nil ? "All profiles" : "Unknown profile"))
                            Button {
                                store.settings.dns.exceptions.removeAll { $0.id == e.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(e.domain)"))
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Add Exception for Domain…") { showExceptionSheet = true }
                        Note(
                            "A domain and all its subdomains skip encrypted DNS. A blank server uses the system resolver. An exception never falls "
                                + "back to the encrypted resolver."
                        )
                    }
                }
                if !repository.profiles.isEmpty {
                    CardSection("Profiles") {
                        ForEach(repository.profiles, id: \.id) { p in profileRow(p, store: store) }
                        Note("While a profile is active it can turn encrypted DNS off or use its own resolvers. Its own exceptions apply as well.")
                    }
                }
                let problems = dns.problems(knownProfileIDs: Set(repository.profiles.map(\.id)))
                if !problems.isEmpty { CardSection("Needs attention") { ForEach(problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.red) } } }
                if dnsTest.canRun {
                    CardSection("Test") {
                        HStack {
                            Button("Run Test") { Task { await dnsTest.run() } }
                            Picker("Domain", selection: $store.settings.dns.testDomainIsCustom) {
                                Text("Random domain").tag(false)
                                Text("Custom domain").tag(true)
                            }.labelsHidden().fixedSize()
                        }
                        if store.settings.dns.testDomainIsCustom {
                            TextField("Domain to look up", text: $store.settings.dns.testDomain).textFieldStyle(.roundedBorder)
                        }
                        if let r = dnsTest.result {
                            Note("\(r.domain): \(r.message)")
                        } else {
                            Note("Looks up a domain with the configured resolvers and reports the result.")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showExceptionSheet) { ExceptionSheet() }
    }
    @ViewBuilder private func profileRow(_ p: Profile, store: SettingsStore) -> some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: p.name)
                Spacer()
                Picker(
                    p.name, selection: Binding(get: { store.settings.dns.mode(forProfile: p.id) }, set: { store.settings.dns.setMode($0, forProfile: p.id) })
                ) {
                    Text("Same as other profiles").tag(DNSProfileMode.base)
                    Text("Encrypted DNS off").tag(DNSProfileMode.encryptionOff)
                    Text("Own resolver").tag(DNSProfileMode.ownResolver)
                }.labelsHidden().fixedSize()
            }
            if store.settings.dns.mode(forProfile: p.id) == .ownResolver {
                ResolverEditor(
                    choice: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.primary ?? DNSResolverChoice() },
                        set: { store.settings.dns.profileResolvers[p.id]?.primary = $0 }), number: 1, status: nil)
                Toggle(
                    "Secondary resolver for \(p.name)",
                    isOn: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.secondary != nil },
                        set: { store.settings.dns.profileResolvers[p.id]?.secondary = $0 ? DNSResolverChoice(preset: "Cloudflare", dnsProtocol: .tls) : nil })
                ).toggleStyle(.checkbox)
                if store.settings.dns.profileResolvers[p.id]?.secondary != nil {
                    ResolverEditor(
                        choice: Binding(
                            get: { store.settings.dns.profileResolvers[p.id]?.secondary ?? DNSResolverChoice() },
                            set: { store.settings.dns.profileResolvers[p.id]?.secondary = $0 }), number: 2, status: nil)
                }
            }
        }
    }
}

/// One resolver: [number] [provider popup] [protocol popup] [status], and the extra fields of a custom resolver below.
private struct ResolverEditor: View {
    @Binding var choice: DNSResolverChoice
    var number: Int
    var status: (text: String, tint: Color)?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "\(number).circle").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                Picker(
                    "Resolver",
                    selection: Binding(
                        get: { choice.preset ?? "custom" },
                        set: { v in
                            if v == "custom" {
                                choice.preset = nil
                            } else if let p = DNSPresets.all.first(where: { $0.name == v }) {
                                choice.preset = v
                                if !p.protocols.contains(choice.dnsProtocol) { choice.dnsProtocol = p.protocols[0] }
                            }
                        })
                ) {
                    ForEach(DNSPresets.all, id: \.name) { Text("\($0.name) (\($0.jurisdiction))").tag($0.name) }
                    Text("Custom…").tag("custom")
                }.labelsHidden().frame(minWidth: 200, maxWidth: 260)
                Picker("Protocol", selection: $choice.dnsProtocol) {
                    let allowed = choice.preset.flatMap { n in DNSPresets.all.first { $0.name == n }?.protocols } ?? DNSProtocolChoice.allCases
                    ForEach(allowed) { Text($0.short).tag($0).help($0.title) }
                }.labelsHidden().frame(width: 110)
                if let status { StatusDot(text: status.text, tint: status.tint) }
                Spacer(minLength: 0)
            }
            if choice.preset == nil {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Server host or name", text: $choice.host)
                    TextField(
                        "Bootstrap IP address (optional, for resolvers given by name)",
                        text: Binding(get: { choice.bootstrapAddress ?? "" }, set: { choice.bootstrapAddress = $0.isEmpty ? nil : $0 }))
                    TextField("Server port", value: $choice.port, format: .number.grouping(.never), prompt: Text("Default \(choice.dnsProtocol.defaultPort)"))
                    if choice.dnsProtocol == .https { TextField("Server URL", text: $choice.url) }
                    if choice.dnsProtocol.isEncrypted { TextField("Server SPKI pin (base64 SHA-256, optional)", text: $choice.spkiBase64) }
                }.textFieldStyle(.roundedBorder).frame(maxWidth: 460).padding(.leading, 30)
            }
            ForEach(choice.validate(), id: \.self) { Text($0).font(.caption).foregroundStyle(.red).padding(.leading, 30) }
        }
    }
}
private struct ExceptionSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var server = ""
    @State private var profileID: String?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Add Exception for Domain…", systemImage: "lock.open").font(.headline)
            TextField("Domain", text: $domain).textFieldStyle(.roundedBorder)
            TextField("Unencrypted DNS server IP (empty for system DNS)", text: $server).textFieldStyle(.roundedBorder)
            Picker("Effective", selection: $profileID) {
                Text("In all profiles").tag(String?.none)
                ForEach(repository.profiles, id: \.id) { Text("Only in \($0.name)").tag(String?.some($0.id)) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    do {
                        try settingsStore.settings.dns.addException(domain: domain, plainServer: server, profileID: profileID)
                        dismiss()
                    } catch { self.error = String(describing: error) }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 440).padding(20)
    }
}

// MARK: Notifications

struct NotificationsPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 780) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Rule Actions") {
                    CheckBlock(
                        "Enable “Show notification” rules",
                        detail: "Off: rules no longer notify you.",
                        isOn: $store.settings.notifications.enableShowNotificationRules)
                    VStack(alignment: .leading, spacing: 8) {
                        CheckBlock(
                            "Enable “Play sound” rules",
                            detail:
                                "Off: rules no longer play sounds. The system asks for notification "
                                + "permission the first time one is sent.",
                            isOn: $store.settings.notifications.enablePlaySoundRules)
                        HStack {
                            Text("Sound")
                            Picker("Sound", selection: $store.settings.notifications.soundName) {
                                ForEach(["Default", "Glass", "Ping", "Pop"], id: \.self) { Text($0).tag($0) }
                            }.labelsHidden().fixedSize()
                        }.padding(.leading, 22).disabled(!store.settings.notifications.enablePlaySoundRules)
                    }
                }
                CardSection("Other Notifications") {
                    CheckBlock(
                        "Automatic profile switching", detail: "Tells you when a new network changed the profile.",
                        isOn: $store.settings.notifications.profileSwitching)
                    CheckBlock(
                        "Blocklist or rule group updates", detail: "Tells you when a list has new entries.",
                        isOn: $store.settings.notifications.subscriptionUpdates)
                    CheckBlock(
                        "Failed blocklist or rule group updates", detail: "Tells you when a list could not be fetched.",
                        isOn: $store.settings.notifications.subscriptionFailures)
                    CheckBlock(
                        "Silent mode connections", detail: "Tells you when a silent mode first denied something.",
                        isOn: $store.settings.notifications.silentModeConnections)
                    CheckBlock(
                        "Connection alert timeout", detail: "Tells you when an alert ran out of time.",
                        isOn: $store.settings.notifications.alertTimeout)
                    CheckBlock(
                        "Denied connections during a system update", detail: "Tells you what was blocked while macOS updated.",
                        isOn: $store.settings.notifications.deniedDuringUpdate)
                    CheckBlock(
                        "Ignored simulated input",
                        detail:
                            "Tells you when input from a script was not accepted.",
                        isOn: $store.settings.notifications.ignoredSimulatedInput)
                }
            }
        }
    }
}

// MARK: Update

struct UpdatePane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(UpdateModel.self) private var updates
    var body: some View {
        @Bindable var store = settingsStore
        let updates = updates
        PaneScaffold(height: 600) {
            VStack(alignment: .leading, spacing: 22) {
                if let problem = updates.configurationProblem {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        Note(
                            "Updates are signed, and the app only trusts a feed signed with the key pinned in it. Until a feed address and key are "
                                + "set in the build, nothing is downloaded."
                        )
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(
                        Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
                }
                grid {
                    CheckRow(title: "Check for updates automatically", isOn: $store.settings.update.automaticChecks)
                    SettingsRow(label: "Check") {
                        Picker("Check", selection: $store.settings.update.interval) { ForEach(UpdateInterval.allCases) { Text($0.title).tag($0.rawValue) } }
                            .labelsHidden().fixedSize()
                            .disabled(!store.settings.update.automaticChecks)
                    }
                    SettingsRow(label: "Channel", detail: "Release offers stable builds only. Beta also offers pre-release builds.") {
                        Picker("Channel", selection: $store.settings.update.channel) {
                            Text("Release").tag(UpdateChannel.release)
                            Text("Beta").tag(UpdateChannel.beta)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Version") {
                        Text(verbatim: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? tr("development build"))
                    }
                }
                VStack(spacing: 8) {
                    HStack {
                        Button("Check Now") { Task { await updates.check(force: true) } }.disabled(!updates.isConfigured || updates.isBusy)
                        if case .checking = updates.state { ProgressView().controlSize(.small) }
                        if case .installing = updates.state { ProgressView().controlSize(.small) }
                    }
                    Text(
                        verbatim: tr("Last checked") + ": "
                            + (store.settings.update.lastChecked.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("Not yet checked"))
                    ).foregroundStyle(.secondary)
                    if let status = updates.statusText, status != updates.configurationProblem {
                        Text(status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).multilineTextAlignment(.center)
                    }
                }.frame(maxWidth: .infinity)
                if let offer = updates.offer {
                    CardSection("Available Update") {
                        LabeledContent("Version", value: "\(offer.version) (\(offer.build))")
                        if offer.sizeBytes > 0 {
                            LabeledContent("Download size", value: ByteCountFormatter.string(fromByteCount: offer.sizeBytes, countStyle: .file))
                        }
                        if let url = offer.releaseNotesURL { Link("Release Notes", destination: url) }
                        HStack {
                            Button("Install Update") { Task { await updates.installOffered() } }.buttonStyle(.borderedProminent).disabled(updates.isBusy)
                            Button("Skip This Version") { updates.skipOffered() }
                        }
                    }
                }
                if !updates.skipped.isEmpty {
                    CardSection("Skipped Versions") {
                        Text(updates.skipped.joined(separator: ", ")).font(.callout)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Stop Skipping") { updates.clearSkipped() }
                            Note("A skipped version is not offered again by automatic checks. Check Now still shows it.")
                        }
                    }
                }
                if updates.isConfigured {
                    CardSection("Previous Version") {
                        VStack(alignment: .leading, spacing: 6) {
                            Button("Go Back to the Previous Version") { updates.rollback() }
                            Note("The updater keeps one previous copy of the app after an update.")
                        }
                    }
                }
            }
        }
    }
}

// MARK: Advanced

struct AdvancedPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(Simulation.self) private var simulation
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @State private var message: String?
    @State private var restoring = ProcessInfo.processInfo.environment["OPENCONNECTION_SHOW_RESTORE"] == "1"
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(height: 760) {
            VStack(alignment: .leading, spacing: 22) {
                CardSection("Review") {
                    CheckBlock(
                        "Mark new rules as unapproved",
                        detail:
                            "New rules from a connection alert or the Network Monitor wait for your review.",
                        isOn: $store.settings.advanced.markNewRulesUnapproved)
                    CheckBlock(
                        "Mark new blocklist entries as unapproved",
                        detail: "New list entries wait for your review.",
                        isOn: $store.settings.advanced.markNewBlocklistEntriesUnapproved)
                    CheckBlock(
                        "Approve rules automatically when selected",
                        detail: "Looking at a new rule counts as reviewing it.",
                        isOn: $store.settings.advanced.approveRulesAutomatically)
                    CheckBlock(
                        "Prefer path-based rules", detail: "New rules match a program by its path only, not by its code signature.",
                        isOn: $store.settings.alert.preferPathBasedRules)
                }
                CardSection("Packet Filter Monitoring") {
                    CheckBlock(
                        "Monitor access to the Berkeley Packet Filter", detail: "Rules for the packet filter are ineffective while monitoring is off.",
                        isOn: Binding(
                            get: { store.settings.advanced.packetFilterMonitoring },
                            set: { on in
                                store.settings.advanced.packetFilterMonitoring = on
                                Task {
                                    if on { await activation.activate(.endpointSecurity) } else { await activation.deactivate(.endpointSecurity) }
                                }
                            }))
                    LabeledContent("Extension", value: activation.state(.endpointSecurity).title)
                }
                CardSection("Statistics") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let t = mirror.status.trafficStatus {
                            LabeledContent("Statistics store", value: StatisticsText.state(t.state))
                            if t.state == .rollbackDetected {
                                Banner(
                                    text:
                                        "An older copy of the statistics was found than the service recorded. New traffic is not recorded and "
                                        + "queries are refused until an administrator accepts the restored data. Rules and decisions are not " + "affected.",
                                    tint: .red)
                            }
                            if t.state == .unavailable {
                                Banner(
                                    text: "The statistics store could not be opened (wrong key or damaged files). Rules and decisions are not affected.",
                                    tint: .red)
                            }
                            if t.droppedJobs > 0 { Note("\(t.droppedJobs) statistics events could not be recorded.") }
                        } else {
                            Note(mirror.isRemote ? "No status reported yet." : "Statistics are kept by the policy service.")
                        }
                        if let p = monitor.feed.statisticsProblem { Note(p) }
                    }
                }
                EncryptionAndLoggingSection()
                CardSection("Diagnostics") { CheckBlock("Keep a diagnostic log", isOn: $store.settings.advanced.keepDiagnosticLog) }
                CardSection("Backup") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            BackupExportMenu() { message = $0 }
                            Button("Restore Backup…") { restoring = true }
                        }
                        Note(
                            "A backup file holds rules, rule groups and profiles. The OpenConnection backup also keeps the fields the standard "
                                + "format has no place for. Restoring asks for an administrator password and saves a copy of the current configuration "
                                + "first."
                        )
                    }
                    HStack {
                        Button("Export App State (JSON)…") { export() }
                        Button("Import App State (JSON)…") { importBackup() }.disabled(store.editingLocked)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Button("Restore Default Settings", role: .destructive) {
                            store.settings = AppSettings()
                            message = "Settings were reset. Rules are unchanged."
                        }
                        if let message { Note(message) }
                    }
                }
            }
        }
        .sheet(isPresented: $restoring) { BackupWizardView() }
    }
    private func export() {
        do {
            let data = try repository.exportBackup()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "OpenConnection Configuration.json"
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
                message = "Exported to \(url.lastPathComponent)."
            }
        } catch { message = "Export failed: \(error)" }
    }
    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try repository.importBackup(Data(contentsOf: url))
            simulation.refresh()
            message = "Imported \(url.lastPathComponent)."
        } catch { message = "Import failed: \(error)" }
    }
}

enum StatisticsText {
    static func state(_ s: TrafficStoreState) -> String {
        switch s {
        case .ok: "Working"
        case .rollbackDetected: "Rollback detected"
        case .unavailable: "Unavailable"
        case .unknown(let text): text
        }
    }
}

struct EncryptionAndLoggingSection: View {
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var keyIdentifier = ""
    @State private var confirming = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            CardSection("Re-encrypt configuration") {
                if !mirror.isRemote {
                    Note("Connect the policy service. An administrator can rewrite its encrypted files under a new key.")
                } else {
                    HStack {
                        TextField("New key identifier", text: $keyIdentifier).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                        Button(busy ? "Re-encrypting…" : "Re-encrypt…") { confirming = true }.disabled(
                            busy || keyIdentifier.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if let r = mirror.status.lastRecrypt {
                        Note("Rewritten under “\(r.keyIdentifier)”: \(r.rewritten.joined(separator: ", ")). Revision \(r.revision).")
                    }
                    Note(
                        "The service rewrites its configuration, settings, state and remembered signatures. It needs the new key to exist, and "
                            + "only an administrator may ask."
                    )
                }
            }
            CardSection("Logging") {
                if !mirror.isRemote {
                    Note("The policy service writes to the system log. Connect it to change how much it writes.")
                } else {
                    if mirror.status.logCategories.isEmpty { Button("Load Categories") { Task { await mirror.refreshLogCategories() } } }
                    ForEach(mirror.status.logCategories, id: \.name) { c in
                        HStack {
                            Text(c.name.capitalized)
                            Spacer()
                            Picker(
                                c.name.capitalized, selection: Binding(get: { c.level }, set: { l in Task { await mirror.setLogCategory(c.name, level: l) } })
                            ) { ForEach(LogLevel.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.labelsHidden().fixedSize()
                        }
                    }
                    if !mirror.status.logCategories.isEmpty {
                        Menu("Set All Categories To") {
                            ForEach(LogLevel.allCases, id: \.self) { l in Button(l.rawValue.capitalized) { Task { await mirror.setLogCategory("*", level: l) } }
                            }
                        }.fixedSize()
                    }
                    Note(
                        "Messages never contain secrets. Anything that names a program, address or rule is marked private in the log. Only an "
                            + "administrator may change this."
                    )
                }
            }
        }
        .confirmationDialog("Re-encrypt the configuration?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Re-encrypt") {
                busy = true
                Task {
                    _ = await mirror.recryptConfiguration(newKeyIdentifier: keyIdentifier.trimmingCharacters(in: .whitespaces))
                    busy = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("If the service cannot read the new key afterwards, the configuration cannot be opened. Make a backup first.")
        }
    }
}

// MARK: allow apps already installed (LuLu)

/// The signed apps in Applications, with the ones that already have an allow rule left out. Signed apps start ticked,
/// unsigned or ad hoc ones unticked; each ticked app gets an allow rule for any server.
struct InstalledAppsSheet: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    struct Candidate: Identifiable {
        let id: String
        let name: String
        let executable: String
        let signature: CodeSignatureInfo?
        var chosen: Bool
    }
    @State private var apps: [Candidate] = []
    @State private var loading = true
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow Apps Already Installed").font(.headline)
            Text("Each ticked app may connect to any server without asking. Deny rules and blocklists still apply.").font(.callout).foregroundStyle(.secondary)
            if loading {
                ProgressView("Reading signatures…").frame(maxWidth: .infinity, minHeight: 200)
            } else if apps.isEmpty {
                Text("Every app in Applications already has an allow rule.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List($apps) { $app in
                    Toggle(isOn: $app.chosen) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: app.name)
                            Text(verbatim: app.signature?.signerDescription ?? tr("Not signed")).font(.caption).foregroundStyle(
                                app.signature?.signer == nil && app.signature?.platformBinary != true ? Theme.ask : .secondary)
                        }
                    }
                }.frame(minHeight: 260)
            }
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(Theme.deny) }
            HStack {
                Text("\(apps.filter(\.chosen).count) of \(apps.count) ticked").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Allow \(apps.filter(\.chosen).count) Apps") { allow() }.keyboardShortcut(.defaultAction).disabled(apps.allSatisfy { !$0.chosen })
            }
        }
        .padding(16).frame(width: 520, height: 460)
        .task { await load() }
    }
    private func load() async {
        let covered = Set(repository.rules.filter { $0.action == .allow && $0.destination == nil && $0.helper == nil }.compactMap { $0.process?.path })
        let found = await Task.detached(priority: .userInitiated) { () -> [(String, String, String)] in
            var out: [(String, String, String)] = []
            for dir in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
                    if let exe = Bundle(url: url)?.executableURL?.path { out.append((url.path, (name as NSString).deletingPathExtension, exe)) }
                }
            }
            return out
        }.value
        var list: [Candidate] = []
        for (bundle, name, exe) in found where !covered.contains(exe) {
            let sig = await CodeSignatureInfo.load(path: exe)
            list.append(Candidate(id: bundle, name: name, executable: exe, signature: sig, chosen: sig?.signer != nil || sig?.platformBinary == true))
        }
        apps = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        loading = false
    }
    private func allow() {
        let outcome = InstalledAppsAllowing.run(apps) { chosen in
            let rules = chosen.map { app -> Rule in
                var r = Rule(id: UUID().uuidString, action: .allow)
                r.process = IdentityPattern(path: app.executable, codeIdentifier: app.signature?.identifier, teamIdentifier: app.signature?.teamIdentifier)
                r.notes = tr("Allowed as an app installed before OpenConnection.")
                return r
            }
            _ = try repository.add(rules, approved: true)
        }
        // Apps that got their rule leave the list, so pressing Allow again after a failure does not add a second rule for them.
        apps = outcome.remaining
        simulation.refresh()
        if let error = outcome.error { problem = String(describing: error) } else { dismiss() }
    }
}

/// Adds the allow rules of the ticked apps in one save: all of them or none (BUG-CFG-05). After a failure no app has a rule yet,
/// so every app stays in the sheet.
enum InstalledAppsAllowing {
    static func run(
        _ apps: [InstalledAppsSheet.Candidate], add: ([InstalledAppsSheet.Candidate]) throws -> Void
    ) -> (remaining: [InstalledAppsSheet.Candidate], error: Error?) {
        let chosen = apps.filter(\.chosen)
        do { try add(chosen) } catch { return (apps, error) }
        return (apps.filter { !$0.chosen }, nil)
    }
}
