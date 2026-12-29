import SwiftUI
import PolicyCore

/// Our own app tile: a shield on a blue gradient. Used by the tour and the About window.
struct AppTile: View {
    var size: CGFloat = 120
    var badge: String?
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: "shield.lefthalf.filled").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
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

/// The last step's state. The welcome changes the operation mode only when the user picked one there; finishing or skipping
/// without a pick leaves the mode as it is, and the page shows the mode in force until then.
struct TourModeChoice: Equatable {
    private(set) var picked: OperationMode?
    mutating func pick(_ mode: OperationMode) { picked = mode }
    func selected(current: OperationMode) -> OperationMode { picked ?? current }
    @MainActor func apply(to controls: QuickControls) { if let picked { controls.operationMode = picked } }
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
    private static let pageCount = 3
    /// `page` is the step to begin with.
    init(page: Int = 0) { _page = State(initialValue: page) }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: welcome
                case 1: turnOn
                default: newApps
                }
            }
            .padding(.horizontal, Theme.Spacing.pt30).padding(.vertical, Theme.Spacing.pt24).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Text(verbatim: tr("Step %lld of %lld", page + 1, Self.pageCount)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if page > 0 { Button("Back") { page -= 1 } }
                if page < Self.pageCount - 1 {
                    // Setting up can wait: the app then says on Home that it does not protect yet.
                    Button(page == 1 && !activation.canRunFilter ? "Set Up Later" : "Continue") { page += 1 }
                        .keyboardShortcut(page == 1 && !activation.canRunFilter ? nil : .defaultAction)
                } else {
                    Button("Done") { finish() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large).padding(Theme.Spacing.pt14)
        }
        .frame(width: 600, height: 480)
        .sheet(isPresented: $reviewingApps) { InstalledAppsSheet() }
    }
    private func finish() {
        modeChoice.apply(to: controls)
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
                Label("Everything is running.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow)
            } else {
                HStack(spacing: 12) {
                    Button("Turn On") { Task { await activation.activateRequired() } }.buttonStyle(.borderedProminent).controlSize(.large)
                        .keyboardShortcut(.defaultAction).disabled(!activation.busy.isEmpty)
                    Text("macOS asks for your permission in System Settings. Come back here afterwards.").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task { await activation.refreshFromSystem() }
        // The permission is given in System Settings, so look again when the person comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activation.refreshFromSystem() }
        }
    }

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
            }
        }
        // The first time, the calm choice is ticked. It counts only when the person leaves with Done and has it before their eyes.
        .onAppear { if !settingsStore.settings.general.welcomeShown, modeChoice.picked == nil { modeChoice.pick(.silentAllow) } }
    }
    private func choice(_ mode: OperationMode, _ title: String, _ detail: String) -> some View {
        let on = modeChoice.selected(current: controls.operationMode) == mode
        return Button {
            modeChoice.pick(mode)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(.title2).foregroundStyle(on ? Color.accentColor : .secondary)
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
            }
            Spacer(minLength: 12)
            if activation.busy.contains(component) {
                ProgressView().controlSize(.small)
            } else {
                Text(verbatim: state.title).font(.callout).lineLimit(2).help(Text(verbatim: state.title)).foregroundStyle(
                    state.isActive ? Theme.allow : .secondary
                ).multilineTextAlignment(.trailing)
                    .frame(maxWidth: 170, alignment: .trailing)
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
                Text("Original network filter and monitor.").foregroundStyle(.secondary)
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
            Text(verbatim: GeoAttribution.text + " (CC BY 4.0)").font(.callout)
            Link(GeoAttribution.url.absoluteString, destination: GeoAttribution.url).font(.callout)
            Link(GeoAttribution.licenseURL.absoluteString, destination: GeoAttribution.licenseURL).font(.callout)
        }.padding(Theme.Spacing.pt16).frame(width: 320, alignment: .leading)
    }
}
