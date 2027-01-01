import SwiftUI
import PolicyCore

/// The app's own icon, as macOS draws it from `app/Resources/AppIcon.icon`. Used by the tour and the About window.
struct AppTile: View {
    /// macOS leaves room for the shadow around the tile: the tile itself is 824 of the picture's 1024 points wide.
    private static let pictureToTile: CGFloat = 1024 / 824
    var size: CGFloat = 120
    var body: some View {
        let picture = size * Self.pictureToTile
        Image(nsImage: Self.icon(NSApplication.shared.applicationIconImage, side: picture)).resizable().interpolation(.high)
            .frame(width: picture, height: picture).frame(width: size, height: size).accessibilityHidden(true)
    }
    /// The icon at the size it is shown. Without it SwiftUI enlarges the small picture macOS hands out first, and the icon is blurred.
    static func icon(_ image: NSImage?, side: CGFloat) -> NSImage {
        guard let sized = image?.copy() as? NSImage else { return NSImage() }
        sized.size = NSSize(width: side, height: side)
        return sized
    }
}

/// The second step's state. The welcome changes how strict the firewall is only when the person picked a preset there and went on. Without a pick
/// everything stays as it is, and the page shows the preset in force until then.
struct TourPresetChoice: Equatable {
    private(set) var picked: FirewallPreset?
    /// The person went on with it. The step then stays, although the Mac is no longer one without decisions.
    private(set) var isMade = false
    /// "Block ads too". Nil until the page came up, or when the list is there already and the page does not ask.
    var blocksAds: Bool?
    /// The welcome asked for the list at some point, so unticking it again has to take it away.
    private var askedForAds = false
    mutating func pick(_ preset: FirewallPreset) { picked = preset }
    /// The first time, the calm choice and the ad list are ticked. They count only when the person goes on and has them before their eyes.
    @MainActor mutating func begin(in repository: RuleRepository) {
        let general = repository.settings.general
        if !general.welcomeShown, picked == nil { picked = .balanced }
        if blocksAds == nil, !repository.has(BuiltInBlocklists.adList) { blocksAds = !general.welcomeShown || general.adListWanted }
    }
    func selected(current: FirewallPreset?) -> FirewallPreset? { picked ?? current }
    /// Whether the welcome has this step. Someone with rules or settings is not asked, unless they open the welcome again.
    @MainActor func isOffered(by repository: RuleRepository) -> Bool { isMade || repository.settings.general.welcomeShown || repository.isUnused }
    /// The background service may have answered while the page was open, and hold rules. Then nothing is changed.
    @MainActor mutating func make(in repository: RuleRepository, history: ChangeHistory) {
        guard isOffered(by: repository) else { return }
        if let blocksAds, (try? repository.guardEditing()) != nil {
            repository.settings.general.adListWanted = blocksAds
            if blocksAds { askedForAds = true }
        }
        guard let picked else { return }
        isMade = true
        history.use(picked, in: repository)
    }
    /// Brings the lists in line with the box. A list that could not be added is still wished for, and comes the next time the service connects.
    /// Says why one that was to go is still there.
    @MainActor func settleAdList(in mirror: ConfigurationMirror) async -> String? {
        guard askedForAds, blocksAds == false else {
            try? await mirror.addWantedAdList()
            return nil
        }
        do { try await mirror.removeAdList() } catch { return tr("The list that blocks ads could not be removed: %@", errorText(error)) }
        return nil
    }
}

/// The step that arrows and swiping lead to: they stop at the first and the last, and never finish the tour.
enum TourPage {
    /// The step a drag asks for: one on to the left, one back to the right, none when it goes up or down more than sideways.
    static func step(forDrag way: CGSize) -> Int { abs(way.width) > abs(way.height) ? (way.width < 0 ? 1 : -1) : 0 }
    static func turned(_ page: Int, by step: Int, count: Int) -> Int { min(max(page + step, 0), count - 1) }
}

/// The first run in three steps: the idea of the app, the one choice that shapes every day, and switching it on. The choice comes first, so that
/// everyone knows what stays allowed before anything is on. Nothing here explains the interface, because each page explains itself (`HelpTopic`).
struct WelcomeTourView: View {
    private enum Page { case welcome, preset, turnOn }
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(QuickControls.self) private var controls
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    @State private var choice = TourPresetChoice()
    @State private var reviewingApps = false
    /// The ad list being added or removed. The next change waits for it, so that a quick Back and Continue ends as the box says.
    @State private var adList: Task<Void, Never>?
    /// Why the ad list is still there although its box was unticked.
    @State private var adListProblem: String?
    /// Which way the steps move: forward from the right, back from the left.
    @State private var forward = true
    /// `page` is the step to begin with.
    init(page: Int = 0) { _page = State(initialValue: page) }
    private var pages: [Page] { choice.isOffered(by: repository) ? [.welcome, .preset, .turnOn] : [.welcome, .turnOn] }
    /// The middle step goes away when the service turns out to have rules, also while a later one shows.
    private var current: Int { TourPage.turned(page, by: 0, count: pages.count) }
    private var shown: Page { pages[current] }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch shown {
                case .welcome: step { welcome }
                case .preset: step { preset }
                case .turnOn: step { turnOn }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            // Swiping: a drag to the left brings the next step.
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 40).onEnded { turn(TourPage.step(forDrag: $0.translation)) })
            .background(arrowKeys)
            Divider()
            HStack(spacing: 10) {
                steps
                Spacer()
                if current > 0 { Button("Back") { go(current - 1) } } else { Button("Skip", action: leave) }
                forwardButton
            }
            .controlSize(.large).padding(Theme.Spacing.pt14)
        }
        .frame(width: 620, height: 560)
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
    /// One button for the way on, whose word changes with the step.
    private var forwardButton: some View {
        // Setting up can wait: the app then says on Home that it does not protect yet.
        let isLast = shown == .turnOn
        let skips = isLast && !activation.canRunFilter
        let word = skips ? tr("Set Up Later") : isLast ? tr("Done") : tr("Continue")
        return Button {
            if isLast { leave() } else { go(current + 1) }
        } label: {
            MorphingText(word)
        }
        .keyboardShortcut(skips ? nil : .defaultAction).motion(.word, value: word)
    }
    /// Every step begins at the same height, so the headings do not jump.
    private func step<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().padding(.horizontal, Theme.Spacing.pt36).padding(.top, Theme.Spacing.pt36).padding(.bottom, Theme.Spacing.pt20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).transition(.step(forward: forward))
    }
    private var steps: some View {
        HStack(spacing: 6) {
            ForEach(pages.indices, id: \.self) { i in
                Capsule().fill(i == current ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: i == current ? 20 : 8, height: 8)
                    // A dot is small, so the click counts around it too.
                    .padding(.vertical, Theme.Spacing.pt8).contentShape(Rectangle()).onTapGesture { turn(i - current) }
            }
        }
        .readsAs(tr("Step %lld of %lld", current + 1, pages.count))
    }
    private var arrowKeys: some View {
        HStack(spacing: 0) {
            Button("") { turn(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { turn(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("", action: leave).keyboardShortcut(.cancelAction)
            if shown == .preset {
                Button("") { Motion.run(.standard) { choice.pick(.balanced) } }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { Motion.run(.standard) { choice.pick(.strict) } }.keyboardShortcut(.downArrow, modifiers: [])
            }
        }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
    private func turn(_ step: Int) {
        let next = TourPage.turned(current, by: step, count: pages.count)
        if next != current { go(next) }
    }
    private func go(_ next: Int) {
        forward = next > current
        // Going on is the person's word for what is ticked.
        if shown == .preset, forward {
            choice.make(in: repository, history: history)
            // With the service here already. Otherwise, and after a failure, it is added when the service comes.
            adList = Task { [choice, adList] in
                await adList?.value
                adListProblem = await choice.settleAdList(in: mirror)
                // The box says what is so, and unticking it again tries again.
                if adListProblem != nil { self.choice.blocksAds = true }
            }
        }
        Motion.run(.standard) { page = next }
        // The cursor stays on the button that turned the page.
        SpokenNews.say(title(of: shown))
    }
    private func title(of page: Page) -> String {
        switch page {
        case .welcome: tr("Welcome to OpenConnection")
        case .preset: tr("How strict should it be?")
        case .turnOn: tr("Turn on protection")
        }
    }
    /// The tour does not come back by itself. With Escape, what is ticked on the page that shows does not count.
    private func leave() {
        settingsStore.settings.general.welcomeShown = true
        dismiss()
    }

    // MARK: 1. the idea

    private var welcome: some View {
        VStack(spacing: 22) {
            AppTile(size: 84)
            VStack(spacing: 8) {
                Text(verbatim: tr("Welcome to OpenConnection")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(verbatim: tr("Your apps talk to sites on the internet all day, mostly without telling you. Here you see it, and you can say no."))
                    .font(.title3).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            ExampleMinute()
            VStack(alignment: .leading, spacing: 8) {
                point("checkmark.shield", tr("Runs quietly in the background. No account, no tracking."))
                point("info.circle", tr("New to all this? This button on every page explains it from the beginning."))
            }
        }
    }
    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 3. switching it on

    private var turnOn: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading("Turn on protection", "OpenConnection adds three parts to macOS. You can see and remove them at any time under System.")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ActivationComponent.allCases) { c in
                    if c != .filterExtension { Divider() }
                    ComponentLine(component: c)
                }
            }
            .padding(.horizontal, Theme.Spacing.pt14).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
            if activation.canRunFilter {
                if allAnswer {
                    Label("Everything is running.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow).transition(.card)
                        .spoken(tr("Everything is running."))
                }
                // Rules made before the service is there would not reach it.
                if repository.preset == .strict, mirror.isRemote { strictOffer.transition(.card) }
            } else {
                turnOnButton.transition(.card)
            }
            if let adListProblem { ProblemText(adListProblem).transition(.card) }
        }
        .motion(.standard, value: activation.states).motion(.standard, value: adListProblem)
        .task { await activation.refreshFromSystem() }
        .task { await activation.noticeApproval() }
        // The permission is given in System Settings, so look again when the person comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
    }
    /// One button: once macOS waits for the person's word, it turns into the way there.
    private var turnOnButton: some View {
        HStack(spacing: 12) {
            Button {
                if waits { activation.openApprovalSettings() } else { Task { await activation.activateRequired() } }
            } label: {
                MorphingText(waits ? tr("Open System Settings") : tr("Turn On"))
            }
            .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction).disabled(!waits && !activation.busy.isEmpty)
            .motion(.word, value: waits)
            Text(
                verbatim: waits
                    ? tr("Turn OpenConnection on there, then come back. This page notices by itself.")
                    : tr("macOS asks for your permission in System Settings. Come back here afterwards.")
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
        }
    }
    /// With Strict the apps that are here already are cut off, unless they are allowed now.
    private var strictOffer: some View {
        HStack(spacing: 12) {
            Button("Allow Apps I Already Have…") { reviewingApps = true }
            Text("Strict blocks them until you allow them.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// macOS can list a part as on that does not answer. Its line says so then.
    private var allAnswer: Bool {
        // While it starts and with protection off nothing is called silent, and nothing has answered either.
        controls.protection == .protected && ActivationComponent.allCases.allSatisfy { activation.state($0).isActive }
    }
    /// macOS waits for the person's word in System Settings.
    private var waits: Bool { ActivationComponent.allCases.contains { activation.state($0) == .awaitingUserApproval } }

    // MARK: 2. how strict

    private var preset: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("How strict should it be?", "You can change this at any time in Settings.")
            PresetCards(selected: choice.selected(current: repository.preset)) { choice.pick($0) }
            if choice.blocksAds != nil { adsSwitch }
        }
        .onAppear { choice.begin(in: repository) }
    }
    private var adsSwitch: some View {
        Toggle(isOn: Binding(get: { choice.blocksAds == true }, set: { choice.blocksAds = $0 })) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Block ads too").font(.headline)
                Text("Downloads the public list Pi-hole starts with, once protection is on and then every week. More lists are on the Blocking page.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .toggleStyle(.switch).padding(Theme.Spacing.pt14)
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
    }
    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: tr(title)).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: tr(text)).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The idea in one look: who talks to whom within a minute, and that one of them is told no.
private struct ExampleMinute: View {
    private struct Call: Identifiable {
        let symbol, app, place: String
        let action: Action
        var id: String { symbol }
    }
    private var calls: [Call] {
        [
            Call(symbol: "macwindow", app: tr("Your browser"), place: tr("The page you open"), action: .allow),
            Call(symbol: "envelope", app: tr("Your mail"), place: tr("New messages"), action: .allow),
            Call(symbol: "gamecontroller", app: tr("A game"), place: tr("An ad company"), action: .deny)
        ]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: tr("One minute on a Mac, for example")).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(calls) { call in
                    if call.id != calls.first?.id { Divider() }
                    line(call)
                }
            }
            .padding(.horizontal, Theme.Spacing.pt14).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
        }
    }
    private func line(_ call: Call) -> some View {
        let word = call.action == .allow ? tr("Allowed") : tr("Blocked")
        return HStack(spacing: 10) {
            Image(systemName: call.symbol).foregroundStyle(.secondary).frame(width: 24)
            Text(verbatim: call.app).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").font(.callout).foregroundStyle(.secondary)
            Text(verbatim: call.place).frame(maxWidth: .infinity, alignment: .leading)
            Label(word, systemImage: call.action.symbol).foregroundStyle(call.action.tint).frame(width: 110, alignment: .leading)
        }
        .padding(.vertical, Theme.Spacing.pt9).readsAs("\(call.app), \(call.place), \(word)")
    }
}

/// One part of OpenConnection, what it is for, and whether it runs.
private struct ComponentLine: View {
    @Environment(ActivationModel.self) private var activation
    @Environment(QuickControls.self) private var controls
    let component: ActivationComponent
    var body: some View {
        let state = activation.shownState(component, protection: controls.protection)
        HStack(spacing: 12) {
            line(state)
            // The page's button leads to System Settings while anything waits, so a part that failed is asked for again here.
            // It stands beside the line, which is read as one element and would swallow it.
            if case .failed = state, !activation.busy.contains(component) {
                Button("Try Again") { Task { await activation.activate(component) } }.controlSize(.small).named(tr("Try Again"), for: component.title)
            }
        }
        .padding(.vertical, Theme.Spacing.pt10)
    }
    private func line(_ state: ActivationState) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: component.title).fontWeight(.medium)
                Text(verbatim: component.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Only what needs words. A part that runs, or was not switched on yet, says so with its symbol.
                if !state.isActive, state != .notInstalled {
                    Text(verbatim: state.title).font(.callout).foregroundStyle(Theme.ask).fixedSize(horizontal: false, vertical: true)
                }
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            if activation.busy.contains(component) {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: state.isActive ? "checkmark.circle.fill" : state == .notInstalled ? "circle" : "exclamationmark.circle.fill").font(.title3)
                    .foregroundStyle(state.isActive ? Theme.allow : state == .notInstalled ? .secondary : Theme.ask)
                    .contentTransition(.symbolEffect(.replace)).accessibilityLabel(Text(verbatim: state.title))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: About

/// About window (spec section 10, `About.nib`): icon, name, version, tagline, acknowledgments. There is no registration line and
/// no vendor link. The scene that shows it is declared in Scenes.swift.
struct AboutView: View {
    @State private var showAcknowledgments = false
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (s?, b?): return tr("Version %@ (%@)", s, b)
        case let (s?, nil): return tr("Version %@", s)
        default: return tr("Development build")
        }
    }
    var body: some View {
        HStack(spacing: 28) {
            AppTile(size: 140)
            VStack(alignment: .leading, spacing: 6) {
                Text("OpenConnection").font(.system(size: Theme.FontSize.pt34, weight: .bold))
                Text(verbatim: version).foregroundStyle(.secondary)
                Text("A private firewall for your Mac.").foregroundStyle(.secondary)
                Spacer(minLength: 14)
                Button("Acknowledgments") { showAcknowledgments = true }
                    .popover(isPresented: $showAcknowledgments, arrowEdge: .bottom) { acknowledgments }
            }
        }
        .padding(Theme.Spacing.pt28).frame(width: 520, height: 220, alignment: .leading)
    }
    private var acknowledgments: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Acknowledgments").font(.headline)
            ForEach(Credit.all) { credit in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(credit.name) (\(credit.licence))")
                    Link(credit.source.absoluteString, destination: credit.source)
                    Link(credit.licenceText.absoluteString, destination: credit.licenceText)
                }.font(.callout)
            }
        }.padding(Theme.Spacing.pt16).frame(width: 320, alignment: .leading)
    }
}
