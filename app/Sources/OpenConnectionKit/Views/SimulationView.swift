import SwiftUI
import PolicyCore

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
                if !sim.notice.isEmpty { Text(verbatim: sim.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).spoken(sim.problem) }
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
                    field("App", $sim.processPath, .app, prompt: tr("Any app"))
                    Button("Choose…") { chooseApp() }
                }
            }
            .takes("Use This App", accepting: [.app], cornerRadius: Theme.Radius.pt8) { items in
                guard let path = items.compactMap(\.app).first else { return }
                sim.use(app: path)
            }
            checked(sim.siteProblem) { ValueRow("Site") { field("Site", $sim.hostname, .site) } }
                .takes("Use This Site", accepting: [.site], cornerRadius: Theme.Radius.pt8) { items in
                    guard let name = items.flatMap(\.sites).first else { return }
                    sim.use(site: name)
                }
            checked(sim.addressProblem) { ValueRow("IP address") { field("IP address", $sim.address, .address) } }
            checked(sim.portProblem) { ValueRow("Port") { field("Port", $sim.port, .port, width: 80) } }
            buttons
        }
        .onAppear { focus = .site }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Try It") { tryIt() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!sim.canSimulate)
            Menu("Make This a Rule") {
                Section("For Every App") { choices(forEveryApp: true) }
                if let app = sim.appName { Section(tr("Only for %@", app)) { choices(forEveryApp: false) } }
            }
            .fixedSize().disabled(settingsStore.editingLocked || sim.site == nil).help("Saves a rule for this site")
            Spacer(minLength: 0)
        }
    }
    private func choices(forEveryApp: Bool) -> some View {
        ForEach([Action.deny, .allow, .ask], id: \.self) { action in Button(action.title) { keep(action, forEveryApp: forEveryApp) } }
    }
    private func keep(_ action: Action, forEveryApp: Bool) {
        let repository = sim.store.repository
        let site = forEveryApp && action == .deny ? sim.site.map(SiteEntry.toBlock) : nil
        let blocked = site.map { repository.saying(tr("%@ is blocked for every app", $0), blocking: [$0]) }
        Motion.run(.lively) {
            do {
                let told = { site.flatMap { site in blocked.map { repository.told($0, blocked: [site]) } } ?? tr("Rule saved") }
                try history.perform(tr("Make This a Rule"), telling: { _ in told() }) { try sim.keep(action, forEveryApp: forEveryApp) }
                sim.simulate()
            } catch { sim.failed(error) }
        }
    }
    private func field(_ label: LocalizedStringKey, _ text: Binding<String>, _ which: Field, width: CGFloat = 380, prompt: String = "") -> some View {
        TextField(label, text: text, prompt: Text(verbatim: prompt)).labelsHidden().accessibilityLabel(label).textFieldStyle(.roundedBorder).frame(
            maxWidth: width
        )
        .focused($focus, equals: which)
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
    @Environment(Navigator.self) private var navigator
    var body: some View {
        PageCard("What Would Happen") {
            if sim.entries.isEmpty { EmptyRow("Try a made-up connection and see what your rules would do.") }
            ForEach(sim.entries) { e in row(e).transition(.card) }
            if sim.entries.contains(where: { $0.decision.ruleID == nil }) {
                Button("Choice for Apps Without a Rule…") { navigator.showSettings(.general) }.buttonStyle(.link)
            }
        }
    }
    private func row(_ e: Simulation.Entry) -> some View {
        HStack(spacing: 10) {
            AppAndPlace(
                path: e.flow.process.path, name: e.flow.process.path.isEmpty ? tr("Any app") : nil,
                place: "\(e.flow.verifiedHostnames?.first ?? e.flow.remoteAddress):\(e.flow.remotePort.map(String.init) ?? "?")")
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
    fileprivate var answer: String {
        switch decision.action {
        case .allow: tr("Would be allowed")
        case .deny: tr("Would be blocked")
        case .ask: tr("Would ask you")
        }
    }
    fileprivate var why: String {
        if allowedAsApple { return tr("Apps from Apple are allowed") }
        return decision.ruleID == nil ? tr("The choice for apps without a rule applies") : tr("One of your rules decided this")
    }
}
