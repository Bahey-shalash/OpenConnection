import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Rounded panel with an optional small heading, shared by the tool screens (Install and Activate, Policy Service, Simulation,
/// Subscriptions, Backup and Restore).
struct ToolCard<Content: View>: View {
    var title: String?
    var tint: Color?
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(verbatim: tr(title)).font(.callout.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader) }
            content()
        }
        .padding(Theme.Spacing.pt12).frame(maxWidth: .infinity, alignment: .leading)
        .background((tint ?? Color.secondary).opacity(tint == nil ? 0.08 : 0.12), in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// Small explanatory line under a control.
struct ToolNote: View {
    let text: String
    var tint: Color = .secondary
    init(_ text: String, tint: Color = .secondary) {
        self.text = text
        self.tint = tint
    }
    var body: some View { Text(verbatim: tr(text)).font(.caption).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
}

// MARK: Install and Activate

/// State of the network filter, DNS proxy, policy service and packet-filter monitor. The state is read from the system when the
/// screen appears, when the app becomes active and on Refresh Status, because nothing is remembered across launches (spec section 10).
struct ActivationView: View {
    @Environment(ActivationModel.self) private var activation
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @State private var confirming: ActivationComponent?
    @State private var confirmingUninstall = false
    private var requiredActive: Int { ActivationComponent.allCases.filter(\.required).filter { shown($0).isActive }.count }
    private func shown(_ c: ActivationComponent) -> ActivationState { activation.shownState(c, protection: controls.protection) }
    private var requiredTotal: Int { ActivationComponent.allCases.filter(\.required).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CategoryHeader(
                    title: "What Is Installed", subtitle: tr("%lld of %lld needed parts are running", requiredActive, requiredTotal),
                    symbol: "shield.lefthalf.filled", tint: requiredActive == requiredTotal ? Theme.allowFill : Theme.askFill)
                Text("These are all the parts OpenConnection adds to macOS. Nothing is added until you ask for it, and you can remove everything here.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !activation.canRunFilter {
                    Button("Turn On All Needed Parts") { Task { await activation.activateRequired() } }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!activation.busy.isEmpty)
                }
                ForEach(ActivationComponent.allCases) { c in componentRow(c) }
                HStack {
                    Button {
                        Task { await activation.refreshFromSystem() }
                    } label: {
                        Label("Refresh Status", systemImage: "arrow.clockwise")
                    }.disabled(activation.refreshing)
                    if activation.refreshing { ProgressView().controlSize(.small) }
                    Spacer()
                    if activation.uninstalling { ProgressView().controlSize(.small) }
                    Button("Uninstall OpenConnection…", role: .destructive) { confirmingUninstall = true }
                        .disabled(activation.uninstalling || !activation.busy.isEmpty)
                }
                if let result = activation.uninstallResult { Banner(text: result, kind: activation.hasLeftovers ? .warning : .news).spoken(tr(result)) }
                if !activation.log.isEmpty {
                    ToolCard {
                        DisclosureGroup("Log", isExpanded: settingsStore.fold("installLog").moving(.standard)) {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(activation.log.suffix(8).enumerated()), id: \.offset) {
                                    Text(verbatim: $0.element).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column, alignment: .leading).frame(maxWidth: .infinity)
        }
        .alive()
        .navigationTitle("System")
        .task { await activation.refreshFromSystem() }
        // The approval happens in System Settings, so look again when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
        .confirmationDialog("Uninstall OpenConnection?", isPresented: $confirmingUninstall, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { Task { await activation.uninstallAll() } }
            Button("Uninstall and Erase Everything", role: .destructive) { Task { await activation.uninstallAll(erasingEverything: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                Removes the network filter and DNS proxy settings first, then the system extensions, then the background service, so connections are \
                never left blocked. macOS asks you to approve removing the extensions. Your rules, settings, history and backups \
                stay on this Mac unless you erase them too.
                """
            )
        }
        .confirmationDialog(
            confirming.map { activation.state($0).isActive ? tr("Turn off “%@”?", $0.title) : tr("Turn on “%@”?", $0.title) } ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible
        ) {
            if let c = confirming {
                if activation.state(c).isActive {
                    Button("Turn Off", role: .destructive) { Task { await activation.deactivate(c) } }
                } else {
                    Button("Turn On") { Task { await activation.activate(c) } }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            if let c = confirming, activation.state(c).isActive {
                Text("Some blocked sites can then get through, and lookups are no longer encrypted. You can turn it on again here.")
            } else {
                Text("macOS may ask for your permission in System Settings.")
            }
        }
    }

    private func componentRow(_ c: ActivationComponent) -> some View {
        let state = shown(c)
        // An optional part that macOS never lets this app add is a fact, not something to act on.
        let calm = !c.required && state.isUnavailable
        return ToolCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: Self.symbol(c)).font(.system(size: Theme.FontSize.pt17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background((calm ? Color.gray : color(state)).gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: c.title).font(.headline).accessibilityAddTraits(.isHeader)
                        if !c.required { PillBadge(text: tr("Optional")) }
                    }
                    Text(verbatim: c.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Label {
                        Text(verbatim: state.title).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: calm ? "minus.circle" : symbol(state)).accessibilityHidden(true)
                    }
                    .font(.callout).foregroundStyle(calm ? .secondary : textColor(state))
                }
                Spacer(minLength: 8)
                if activation.busy.contains(c) { ProgressView().controlSize(.small) }
                // No button that could only refuse: a part this copy can never add, and one that only goes with Uninstall.
                if state == .awaitingUserApproval {
                    Button("Open System Settings") { activation.openApprovalSettings() }.named(tr("Open System Settings"), for: c.title)
                } else if state == .notAnswering {
                    Button("Restart") { Task { await activation.restart(c) } }.buttonStyle(.borderedProminent).named(tr("Restart"), for: c.title)
                } else if state.isActive ? c.canTurnOff : (c.required || !state.isUnavailable) {
                    Button {
                        confirming = c
                    } label: {
                        MorphingText(state.isActive ? tr("Turn Off…") : tr("Turn On…"))
                    }
                    .accessibilityLabel(Text(verbatim: (state.isActive ? tr("Turn Off…") : tr("Turn On…")) + ", " + c.title))
                    .motion(.word, value: state.isActive).disabled(activation.busy.contains(c))
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
    private static func symbol(_ c: ActivationComponent) -> String {
        switch c {
        case .filterExtension: "shield.lefthalf.filled"
        case .dnsProxy: "lock.shield"
        case .policyDaemon: "gearshape.2"
        case .endpointSecurity: "waveform.path.ecg"
        }
    }
    private func symbol(_ s: ActivationState) -> String {
        switch s {
        case .active: "checkmark.circle.fill"
        case .failed, .unavailable, .notAnswering: "exclamationmark.triangle"
        case .awaitingUserApproval, .requested: "hourglass"
        case .notInstalled: "circle"
        case .turnedOff: "pause.circle"
        }
    }
    private func textColor(_ s: ActivationState) -> Color {
        switch s {
        case .active: Theme.allow
        case .failed, .notAnswering: Theme.deny
        case .unavailable: Theme.ask
        case .awaitingUserApproval, .requested, .notInstalled, .turnedOff: .secondary
        }
    }
    /// The fill of the part's tile.
    private func color(_ s: ActivationState) -> Color {
        switch s {
        case .active: Theme.allowFill
        case .failed, .notAnswering: Theme.denyFill
        case .unavailable: Theme.askFill
        case .awaitingUserApproval, .requested: .blue
        case .notInstalled, .turnedOff: .gray
        }
    }
}

// MARK: Connection to the service

/// Whether this app reaches its background service. How it finds the service waits behind a fold: hardly anyone ever changes it.
struct ServicePanel: View {
    @Environment(ServiceConnection.self) private var agent
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    private var showDetails: Bool { settingsStore.openFolds.contains("service") }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("The background service checks every connection, also while this app is closed. This app only shows what it does and changes its rules.")
                    .font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let notice = mirror.status.repairNotice(groupName: mirror.repository.groupName) { Banner(text: notice).transition(.strip) }
                if let message = mirror.syncMessage { Banner(text: message).spoken(tr(message)).transition(.strip) }
                state
                PageCard("How the Service Is Found") {
                    Button {
                        Motion.run(.standard) { settingsStore.fold("service").wrappedValue.toggle() }
                    } label: {
                        MorphingText(showDetails ? tr("Hide") : tr("Change…"))
                    }
                    .motion(.word, value: showDetails).buttonStyle(.link)
                } content: {
                    EmptyRow("OpenConnection finds its own service. Change this only to connect to another one.")
                    if showDetails { details(agent).transition(.card) }
                }
            }
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .alive()
        .motion(.standard, value: mirror.syncMessage)
        .motion(.quick, value: agent.authenticated)
        .navigationTitle("System")
    }

    private var state: some View {
        PageCard("Background Service") {
            HStack(spacing: 12) {
                Image(systemName: agent.authenticated ? "checkmark.circle.fill" : agent.busy ? "hourglass" : "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(agent.authenticated ? Theme.allow : agent.busy ? .secondary : Theme.ask)
                    .contentTransition(.symbolEffect(.replace)).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.authenticated ? "Connected" : agent.busy ? "Connecting…" : "Not connected").fontWeight(.medium)
                    Text(
                        mirror.isRemote
                            ? "You see and change the rules in force."
                            : "Rules and settings are kept in this app until it connects. Then the ones of the service take their place."
                    ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !agent.authenticated {
                        Text(verbatim: agent.status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 8)
                if agent.busy { ProgressView().controlSize(.small) }
                if agent.authenticated || agent.busy {
                    Button("Disconnect") { agent.disconnect() }
                } else {
                    Button("Connect") { agent.connect() }.buttonStyle(.borderedProminent).disabled(!agent.configured)
                }
            }
        }
    }
    private func details(_ service: ServiceConnection) -> some View {
        @Bindable var agent = service
        return VStack(alignment: .leading, spacing: 10) {
            ValueRow("Service name") { field("Service name", $agent.serviceName) }
            ValueRow("Runs for the whole Mac") { Toggle("Runs for the whole Mac", isOn: $agent.privilegedService).toggleStyle(.switch).labelsHidden() }
            ValueRow("Recognise it by an exact fingerprint") {
                Toggle("Recognise it by an exact fingerprint", isOn: $agent.useExactDevelopmentHash.moving()).toggleStyle(.switch).labelsHidden()
            }
            if agent.useExactDevelopmentHash {
                ValueRow("Fingerprint (40 characters)") { field("Fingerprint (40 characters)", $agent.developmentHash) }
                ToolNote("The code hash of one build, for development. The next update has another one.")
            } else {
                ValueRow("Developer team (10 characters)") { field("Developer team (10 characters)", $agent.developerTeam) }
                ValueRow("Identifier") { field("Identifier", $agent.serviceBundleIdentifier) }
            }
        }
    }
    private func field(_ label: LocalizedStringKey, _ text: Binding<String>) -> some View {
        TextField(label, text: text).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 380)
    }
}

// MARK: Try your rules

/// A made-up connection and what the rules would do with it. It reads from top to bottom: who, where to, the answer.
struct SimulationView: View {
    @Environment(Simulation.self) private var sim
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Make up a connection and see what your rules would do with it. Nothing is sent.").font(.title3).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SimulationForm()
                SimulationResults()
                if !sim.notice.isEmpty { Text(verbatim: sim.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).spoken(sim.notice) }
            }
            .motion(.lively, value: sim.entries.first?.id)
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.column).frame(maxWidth: .infinity)
        }
        .alive()
        .navigationTitle("System")
    }
}

/// Who connects and where to: typed, chosen or dropped. "Try It" asks the rules, "Make This a Rule" keeps the answer.
private struct SimulationForm: View {
    @Environment(ChangeHistory.self) private var history
    @Environment(Simulation.self) private var sim
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    @FocusState private var focus: Field?
    private enum Field { case app, site, address, port }
    var body: some View {
        @Bindable var sim = sim
        PageCard("A Made-Up Connection") {
            Text(verbatim: mirror.isRemote ? tr("Uses the rules in force") : tr("Uses the rules of this app")).font(.callout)
                .foregroundStyle(.secondary)
        } content: {
            ValueRow("App") {
                HStack {
                    field("App", $sim.processPath, .app)
                    Button("Choose…") { chooseApp() }
                }
            }
            .takes("Use This App", accepting: [.app], cornerRadius: Theme.Radius.pt8) { items in
                guard let path = items.compactMap(\.app).first else { return }
                sim.use(app: path)
            }
            ValueRow("Site") { field("Site", $sim.hostname, .site) }
                .takes("Use This Site", accepting: [.site], cornerRadius: Theme.Radius.pt8) { items in
                    guard let name = items.flatMap(\.sites).first else { return }
                    sim.use(site: name)
                }
            checked(sim.addressProblem) { ValueRow("IP address") { field("IP address", $sim.address, .address) } }
            checked(sim.portProblem) { ValueRow("Port") { field("Port", $sim.port, .port, width: 80) } }
            buttons
        }
        .onAppear { focus = .app }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Try It") { tryIt() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!sim.canSimulate)
            Menu("Make This a Rule") {
                ForEach([Action.allow, .deny, .ask], id: \.self) { action in
                    Button(action.title) {
                        sim.selectedAction = action
                        Motion.run(.lively) {
                            history.perform(tr("Make This a Rule"), saying: tr("Rule saved")) { sim.addDomainRule() }
                        }
                    }
                }
            }
            .fixedSize().disabled(settingsStore.editingLocked || sim.hostname.isEmpty).help("Saves a rule for this app and this site")
            Spacer(minLength: 0)
        }
    }
    private func field(_ label: LocalizedStringKey, _ text: Binding<String>, _ which: Field, width: CGFloat = 380) -> some View {
        TextField(label, text: text).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: width).focused($focus, equals: which)
            .onSubmit { tryIt() }
    }
    /// A field's row with what is wrong with it underneath.
    private func checked(_ problem: String?, @ViewBuilder _ row: () -> some View) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            row()
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(Theme.deny).spoken(problem) }
        }
    }
    private func tryIt() {
        guard sim.canSimulate else { return }
        Motion.run(.lively) { sim.simulate() }
        // The answer shows up in another card.
        if let new = sim.entries.first { SpokenNews.say(SpokenNews.sentences([new.answer, new.why])) }
    }
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application, .unixExecutable]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sim.use(app: url.path)
    }
}

/// What the rules answered, the newest first.
private struct SimulationResults: View {
    @Environment(Simulation.self) private var sim
    var body: some View {
        PageCard("What Would Happen") {
            if sim.entries.isEmpty { EmptyRow("Try a made-up connection and see what your rules would do.") }
            ForEach(sim.entries) { e in row(e).transition(.card) }
        }
    }
    private func row(_ e: Simulation.Entry) -> some View {
        HStack(spacing: 10) {
            AppAndPlace(
                path: e.flow.process.path, place: "\(e.flow.verifiedHostnames?.first ?? e.flow.remoteAddress):\(e.flow.remotePort.map(String.init) ?? "?")")
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Label {
                    Text(verbatim: e.answer).fontWeight(.medium)
                } icon: {
                    Image(systemName: e.decision.action.symbol)
                }
                .foregroundStyle(e.decision.action.tint)
                Text(verbatim: e.why).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Simulation.Entry {
    fileprivate var answer: String { answeredAs.map { tr("Answered %@", $0.title) } ?? decision.action.title }
    fileprivate var why: String { decision.ruleID == nil ? tr("The choice for new apps applies") : tr("One of your rules decided this") }
}
