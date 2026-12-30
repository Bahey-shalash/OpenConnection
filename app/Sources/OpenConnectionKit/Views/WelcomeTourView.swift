import SwiftUI
import PolicyCore

/// Our own app tile: a shield on a blue gradient. Used by the tour and the About window.
struct AppTile: View {
    var size: CGFloat = 120
    var badge: String?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                ShieldShape().fill(.white)
                ConnectionShape().fill(Theme.appIconBottom)
            }
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [Theme.appIconTop, Theme.appIconBottom], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.225)
            )
            .shadow(color: .black.opacity(0.25), radius: size * 0.05, y: size * 0.03)
            if let badge {
                Image(systemName: badge).font(.system(size: size * 0.36)).symbolRenderingMode(.palette).foregroundStyle(.white, Theme.allowFill)
                    .background(Circle().fill(.background).padding(size * 0.03)).offset(x: size * 0.1, y: size * 0.1)
            }
        }.accessibilityHidden(true)
    }
}

/// The shield of the app's icon, in the icon's own proportions (`app/Resources/AppIcon.icon`, drawn on 1024 points).
private struct ShieldShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 512, y: 196))
        p.addCurve(to: CGPoint(x: 776, y: 292), control1: CGPoint(x: 598, y: 262), control2: CGPoint(x: 686, y: 288))
        p.addLine(to: CGPoint(x: 776, y: 520))
        p.addCurve(to: CGPoint(x: 512, y: 846), control1: CGPoint(x: 776, y: 676), control2: CGPoint(x: 672, y: 786))
        p.addCurve(to: CGPoint(x: 248, y: 520), control1: CGPoint(x: 352, y: 786), control2: CGPoint(x: 248, y: 676))
        p.addLine(to: CGPoint(x: 248, y: 292))
        p.addCurve(to: CGPoint(x: 512, y: 196), control1: CGPoint(x: 338, y: 288), control2: CGPoint(x: 426, y: 262))
        p.closeSubpath()
        return p.applying(CGAffineTransform(scaleX: rect.width / 1024, y: rect.height / 1024))
    }
}
/// The connection across it: one of the map's arcs, with a place at each end.
private struct ConnectionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var arc = Path()
        arc.move(to: CGPoint(x: 392, y: 636))
        arc.addCurve(to: CGPoint(x: 632, y: 400), control1: CGPoint(x: 392, y: 500), control2: CGPoint(x: 500, y: 400))
        var p = arc.strokedPath(StrokeStyle(lineWidth: 48, lineCap: .round))
        for end in [CGPoint(x: 392, y: 636), CGPoint(x: 632, y: 400)] { p.addEllipse(in: CGRect(x: end.x - 58, y: end.y - 58, width: 116, height: 116)) }
        return p.applying(CGAffineTransform(scaleX: rect.width / 1024, y: rect.height / 1024))
    }
}

/// The last step's state. The welcome changes the operation mode only when the user picked one there; finishing or skipping
/// without a pick leaves the mode as it is, and the page shows the mode in force until then.
struct TourModeChoice: Equatable {
    private(set) var picked: OperationMode?
    mutating func pick(_ mode: OperationMode) { picked = mode }
    func selected(current: OperationMode) -> OperationMode { picked ?? current }
    @MainActor func apply(to controls: QuickControls) { if let picked { controls.operationMode = picked } }
}

/// The step that arrows and swiping lead to: they stop at the first and the last, and never finish the tour.
enum TourPage {
    /// The step a drag asks for: one on to the left, one back to the right, none when it goes up or down more than sideways.
    static func step(forDrag way: CGSize) -> Int { abs(way.width) > abs(way.height) ? (way.width < 0 ? 1 : -1) : 0 }
    static func turned(_ page: Int, by step: Int, count: Int) -> Int { min(max(page + step, 0), count - 1) }
}

/// The first run in three steps: what the app does, switching it on, and the one choice that shapes every day. Nothing here explains the
/// interface, because each page says itself what it is for.
struct WelcomeTourView: View {
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(\.dismiss) private var dismiss
    @State private var page: Int
    @State private var modeChoice = TourModeChoice()
    @State private var reviewingApps = false
    /// Which way the steps move: forward from the right, back from the left.
    @State private var forward = true
    private static let pageCount = 3
    /// `page` is the step to begin with.
    init(page: Int = 0) { _page = State(initialValue: page) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch page {
                case 0: step { welcome }
                case 1: step { turnOn }
                default: step { newApps }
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
                if page > 0 { Button("Back") { go(page - 1) } }
                forwardButton
            }
            .controlSize(.large).padding(Theme.Spacing.pt14)
        }
        .frame(width: 620, height: 520)
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
    /// One button for the way on, whose word changes with the step.
    private var forwardButton: some View {
        // Setting up can wait: the app then says on Home that it does not protect yet.
        let skips = page == 1 && !activation.canRunFilter
        let isLast = page == Self.pageCount - 1
        let word = isLast ? tr("Done") : skips ? tr("Set Up Later") : tr("Continue")
        return Button {
            if isLast { finish() } else { go(page + 1) }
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
            ForEach(0..<Self.pageCount, id: \.self) { i in
                Capsule().fill(i == page ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: i == page ? 20 : 8, height: 8)
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: tr("Step %lld of %lld", page + 1, Self.pageCount)))
    }
    private var arrowKeys: some View {
        HStack(spacing: 0) {
            Button("") { turn(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { turn(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("", action: leave).keyboardShortcut(.cancelAction)
            if page == 2 {
                Button("") { Motion.run(.standard) { modeChoice.pick(.silentAllow) } }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { Motion.run(.standard) { modeChoice.pick(.interactive) } }.keyboardShortcut(.downArrow, modifiers: [])
            }
        }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
    private func turn(_ step: Int) {
        let next = TourPage.turned(page, by: step, count: Self.pageCount)
        if next != page { go(next) }
    }
    private func go(_ next: Int) {
        forward = next > page
        Motion.run(.standard) { page = next }
        // The cursor stays on the button that turned the page.
        SpokenNews.say(tr(["See what your Mac talks to. Decide once.", "Turn on protection", "When a new app connects"][next]))
    }
    private func finish() {
        modeChoice.apply(to: controls)
        leave()
    }
    /// Escape: the tour does not come back by itself, and what was ticked in it does not count.
    private func leave() {
        settingsStore.settings.general.welcomeShown = true
        dismiss()
    }

    // MARK: 1. what it does

    private var welcome: some View {
        VStack(spacing: 24) {
            AppTile(size: 96)
            Text("See what your Mac talks to. Decide once.").font(.largeTitle.bold()).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) {
                point("globe.europe.africa", "Every app and every place it connects to, on a map.")
                point("hand.raised", "Ads and trackers blocked for the whole Mac.")
                point("checkmark.shield", "Runs quietly in the background. No account, no tracking.")
            }
        }
    }
    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.tint).frame(width: 32).accessibilityHidden(true)
            Text(verbatim: tr(text)).font(.title3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 2. switching it on

    private var turnOn: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading("Turn on protection", "OpenConnection adds three parts to macOS. You can see and remove them at any time under System.")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ActivationComponent.allCases.filter(\.required)) { c in
                    if c != .filterExtension { Divider() }
                    ComponentLine(component: c)
                }
            }
            .padding(.horizontal, Theme.Spacing.pt14).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
            if activation.canRunFilter {
                Label("Everything is running.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow).transition(.card)
                    .spoken(tr("Everything is running."))
            } else {
                // One button: once macOS waits for the person's word, it turns into the way there.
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
                .transition(.card)
            }
        }
        .motion(.standard, value: activation.states)
        .task { await activation.refreshFromSystem() }
        // The permission is given in System Settings, so look again when the person comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
    }

    /// macOS waits for the person's word in System Settings.
    private var waits: Bool { ActivationComponent.allCases.contains { $0.required && activation.state($0) == .awaitingUserApproval } }

    // MARK: 3. new apps

    private var newApps: some View {
        VStack(alignment: .leading, spacing: 20) {
            heading("When a new app connects", "Blocked sites stay blocked either way. You can change this at any time on Home.")
            VStack(spacing: 10) {
                choice(.silentAllow, "Let it through", "Recommended. You are not interrupted, and you can look at every app later.")
                choice(.interactive, "Ask me", "You get a question for every app you have not decided about. Expect several on the first day.")
            }
            if modeChoice.selected(current: controls.operationMode) == .interactive {
                HStack(spacing: 12) {
                    Button("Allow Apps I Already Have…") { reviewingApps = true }
                    Text("Saves you most of the first questions.").font(.callout).foregroundStyle(.secondary)
                }
                .transition(.card)
            }
        }
        // The first time, the calm choice is ticked. It counts only when the person leaves with Done and has it before their eyes.
        .onAppear { if !settingsStore.settings.general.welcomeShown, modeChoice.picked == nil { modeChoice.pick(.silentAllow) } }
    }
    private func choice(_ mode: OperationMode, _ title: String, _ detail: String) -> some View {
        let on = modeChoice.selected(current: controls.operationMode) == mode
        return Button {
            Motion.run(.standard) { modeChoice.pick(mode) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.title2).foregroundStyle(on ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tr(title)).font(.headline)
                    Text(verbatim: tr(detail)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.pt14).contentShape(Rectangle())
            .background(on ? Color.accentColor.opacity(0.12) : Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt12))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.pt12).strokeBorder(on ? Color.accentColor : .clear))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func heading(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: tr(title)).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(verbatim: tr(text)).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One part of OpenConnection, what it is for, and whether it runs.
private struct ComponentLine: View {
    @Environment(ActivationModel.self) private var activation
    let component: ActivationComponent
    var body: some View {
        let state = activation.state(component)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: component.title).fontWeight(.medium)
                Text(verbatim: component.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Only what needs words. A part that runs, or was not switched on yet, says so with its symbol.
                if !state.isActive, state != .notInstalled {
                    Text(verbatim: state.title).font(.callout).foregroundStyle(Theme.ask).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if activation.busy.contains(component) {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: state.isActive ? "checkmark.circle.fill" : state == .notInstalled ? "circle" : "exclamationmark.circle.fill").font(.title3)
                    .foregroundStyle(state.isActive ? Theme.allow : state == .notInstalled ? .secondary : Theme.ask)
                    .contentTransition(.symbolEffect(.replace)).accessibilityLabel(Text(verbatim: state.title))
            }
        }
        .padding(.vertical, Theme.Spacing.pt10).accessibilityElement(children: .combine)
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
