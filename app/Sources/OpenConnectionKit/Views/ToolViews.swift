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
            if let title { Text(verbatim: tr(title)).font(.callout.weight(.semibold)).foregroundStyle(.secondary) }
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
    @State private var confirming: ActivationComponent?
    @State private var confirmingUninstall = false
    private var requiredActive: Int { ActivationComponent.allCases.filter(\.required).filter { activation.state($0).isActive }.count }
    private var requiredTotal: Int { ActivationComponent.allCases.filter(\.required).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CategoryHeader(
                    title: "What Is Installed", subtitle: tr("%lld of %lld needed parts are running", requiredActive, requiredTotal),
                    symbol: "shield.lefthalf.filled", tint: activation.canRunFilter ? Theme.allowFill : Theme.askFill)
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
                    Button("Uninstall OpenConnection…", role: .destructive) { confirmingUninstall = true }.disabled(activation.uninstalling)
                }
                if let result = activation.uninstallResult { Banner(text: result, tint: activation.hasLeftovers ? .orange : .blue) }
                if !activation.log.isEmpty {
                    ToolCard {
                        DisclosureGroup("Log") {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(activation.log.suffix(8).enumerated()), id: \.offset) {
                                    Text(verbatim: $0.element).font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.padding(Theme.Spacing.pt20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }
        .navigationTitle("System")
        .task { await activation.refreshFromSystem() }
        // The approval happens in System Settings, so look again when the user comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
        .confirmationDialog("Uninstall OpenConnection?", isPresented: $confirmingUninstall, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { Task { await activation.uninstallAll() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                Removes the network filter and DNS proxy settings first, then the system extensions, then the background service, so connections are \
                never left blocked. macOS asks you to approve removing the extensions. Your rules, settings and history stay on this Mac.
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
        let state = activation.state(c)
        // An optional part that macOS never lets this app add is a fact, not something to act on.
        let calm = !c.required && state.isUnavailable
        return ToolCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: Self.symbol(c)).font(.system(size: Theme.FontSize.pt17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background((calm ? Color.gray : color(state)).gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: c.title).font(.headline)
                        if !c.required { PillBadge(text: tr("Optional")) }
                    }
                    Text(verbatim: c.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Label {
                        Text(verbatim: state.title).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: calm ? "minus.circle" : symbol(state))
                    }
                    .font(.callout).foregroundStyle(calm ? .secondary : textColor(state))
                }
                Spacer(minLength: 8)
                if activation.busy.contains(c) { ProgressView().controlSize(.small) }
                // No button that could only refuse: a part this copy can never add, and one that only goes with Uninstall.
                if state == .awaitingUserApproval {
                    Button("Open System Settings") { activation.openApprovalSettings() }
                } else if state.isActive ? c.canTurnOff : (c.required || !state.isUnavailable) {
                    Button(state.isActive ? "Turn Off…" : "Turn On…") { confirming = c }.disabled(activation.busy.contains(c))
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
        case .failed, .unavailable: "exclamationmark.triangle"
        case .awaitingUserApproval, .requested: "hourglass"
        case .notInstalled: "circle"
        case .turnedOff: "pause.circle"
        }
    }
    private func textColor(_ s: ActivationState) -> Color {
        switch s {
        case .active: Theme.allow
        case .failed: Theme.deny
        case .unavailable: Theme.ask
        case .awaitingUserApproval, .requested, .notInstalled, .turnedOff: .secondary
        }
    }
    /// The fill of the part's tile.
    private func color(_ s: ActivationState) -> Color {
        switch s {
        case .active: Theme.allowFill
        case .failed: Theme.denyFill
        case .unavailable: Theme.askFill
        case .awaitingUserApproval, .requested: .blue
        case .notInstalled, .turnedOff: .gray
        }
    }
}

// MARK: Policy Service

struct ServicePanel: View {
    @Environment(ServiceConnection.self) private var agent
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var agent = agent
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CategoryHeader(
                    title: "Background Service", subtitle: mirror.isRemote ? tr("Connected") : tr("Not connected"),
                    symbol: "server.rack", tint: mirror.isRemote ? Theme.allowFill : .gray)
                ToolCard(title: "Authenticated background service") {
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                        SettingsRow(label: "Mach service name") { TextField("Installed Mach service name", text: $agent.serviceName).labelsHidden() }
                        SettingsRow(label: "Domain") { Toggle("System daemon (privileged launchd domain)", isOn: $agent.privilegedService) }
                        SettingsRow(label: "Identity check") { Toggle("Use exact code-directory hash for development", isOn: $agent.useExactDevelopmentHash) }
                        if agent.useExactDevelopmentHash {
                            SettingsRow(
                                label: "Code-directory hash", detail: "Obtain this exact hash from trusted local installation state. An update changes the pin."
                            ) {
                                TextField("Expected service code-directory hash (40 hexadecimal characters)", text: $agent.developmentHash).labelsHidden()
                            }
                        } else {
                            SettingsRow(label: "Developer team") {
                                TextField("Expected developer team (10 characters)", text: $agent.developerTeam).labelsHidden()
                            }
                            SettingsRow(label: "Bundle identifier") {
                                TextField("Expected service bundle identifier", text: $agent.serviceBundleIdentifier).labelsHidden()
                            }
                        }
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Button("Connect") { agent.connect() }.buttonStyle(.borderedProminent).disabled(!agent.configured || agent.busy)
                        Button("Disconnect") { agent.disconnect() }
                        if agent.busy { ProgressView().controlSize(.small) }
                        Spacer(minLength: 8)
                        Circle().fill(statusTint).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(verbatim: agent.status).font(.callout).lineLimit(2).textSelection(.enabled).multilineTextAlignment(.trailing)
                    }
                }
                ToolNote("Most people never need this page: OpenConnection finds its own service. It is for connecting to another one.")
                ToolCard(title: "What connecting changes") {
                    Label {
                        Text(
                            verbatim: tr(
                                mirror.isRemote
                                    ? """
                                    Connected: rules, groups, profiles and settings are read from and written to the service with revision checks. The \
                                    local configuration is kept aside and returns when you disconnect. Simulation uses the service's rules while \
                                    connected.
                                    """
                                    : """
                                    Not connected: rules, profiles and settings are stored locally in this app. When you connect, the service's \
                                    configuration replaces them on screen until you disconnect.
                                    """
                            )
                        ).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: mirror.isRemote ? "link" : "externaldrive")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if let notice = mirror.status.repairNotice(groupName: mirror.repository.groupName) { Banner(text: notice, tint: .orange) }
                if let message = mirror.syncMessage { Banner(text: message) }
            }.padding(Theme.Spacing.pt20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
        }.navigationTitle("System")
    }
    private var statusTint: Color { agent.authenticated ? Theme.allow : agent.busy ? Theme.ask : agent.configured ? .gray : Theme.deny }
}

// MARK: Simulation

struct SimulationView: View {
    @Environment(Simulation.self) private var sim
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var importing = false
    var body: some View {
        @Bindable var sim = sim
        VStack(alignment: .leading, spacing: 12) {
            CategoryHeader(
                title: "Simulation",
                subtitle: mirror.isRemote ? tr("Using the background service's rules") : tr("Using this app's rules"),
                symbol: "testtube.2", tint: .purple)
            ToolCard(title: "Synthetic connection") {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    SettingsRow(label: "Application") { TextField("Application executable path", text: $sim.processPath).labelsHidden() }
                    SettingsRow(label: "Hostname") { TextField("Verified hostname", text: $sim.hostname).labelsHidden() }
                    SettingsRow(label: "Remote IP") { TextField("Remote IP", text: $sim.address).labelsHidden() }
                    SettingsRow(label: "Port") { TextField("Port", text: $sim.port).labelsHidden().frame(width: 80) }
                }
                ToolNote("Everything here is test data. If the result is Ask, a question appears.")
            }
            HStack(spacing: 8) {
                Button("Evaluate connection", systemImage: "play.fill") { sim.simulate() }.buttonStyle(.borderedProminent)
                Picker("Action", selection: $sim.selectedAction) {
                    Text("Allow").tag(Action.allow)
                    Text("Block").tag(Action.deny)
                    Text("Ask").tag(Action.ask)
                }.frame(maxWidth: 200)
                Button("Add domain rule", systemImage: "plus") { sim.addDomainRule() }
                Spacer()
                Button("Import Policy…") { importing = true }
            }
            List(sim.entries) { e in row(e) }
                .listStyle(.inset).overlay {
                    if sim.entries.isEmpty {
                        ContentUnavailableView(
                            "No test connections", systemImage: "network", description: Text("Try a made-up connection and see what your rules would do."))
                    }
                }
                .frame(minHeight: 160)
            Text(verbatim: sim.notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        .padding(Theme.Spacing.pt20).navigationTitle("System")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            switch r {
            case .success(let url): sim.importPolicy(url)
            case .failure(let e): sim.notice = errorText(e)
            }
        }
    }
    private func row(_ e: Simulation.Entry) -> some View {
        HStack(spacing: 10) {
            VerdictGlyph(action: e.decision.action, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: (e.flow.process.path as NSString).lastPathComponent).font(.headline).lineLimit(1)
                Text(
                    verbatim:
                        "\(e.flow.verifiedHostnames?.first ?? e.flow.remoteAddress) · \(e.flow.remoteAddress):\(e.flow.remotePort.map(String.init) ?? "?")"
                ).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(verbatim: e.answeredAs.map { tr("Answered %@", $0.title) } ?? e.decision.action.title).bold()
                Text(verbatim: e.decision.ruleID.map { tr("Rule %@", String($0.prefix(8))) } ?? tr("New Apps")).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, Theme.Spacing.pt3)
    }
}
