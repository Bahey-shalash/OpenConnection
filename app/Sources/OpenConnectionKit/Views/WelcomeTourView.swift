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
                Image(systemName: badge).font(.system(size: size * 0.36)).symbolRenderingMode(.palette).foregroundStyle(.white, Theme.allow)
                    .background(Circle().fill(.background).padding(size * 0.03)).offset(x: size * 0.1, y: size * 0.1)
            }
        }.accessibilityHidden(true)
    }
}

/// The mode page's state. The tour changes the operation mode only when the user picked one there; finishing or skipping
/// without a pick leaves the mode as it is, and the page shows the mode in force until then.
struct TourModeChoice: Equatable {
    private(set) var picked: OperationMode?
    mutating func pick(_ mode: OperationMode) { picked = mode }
    func selected(current: OperationMode) -> OperationMode { picked ?? current }
    @MainActor func apply(to controls: QuickControls) { if let picked { controls.operationMode = picked } }
}

/// First-run tour. Our own words and drawings: what alerts are, how to choose a mode, where lists and groups come from, and
/// where the Control Center and the Network Monitor are (spec section 10: Welcome, Intro, Mode, Blocklists and rule groups,
/// Control Center, Network Monitor, Finish).
struct WelcomeTourView: View {
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var modeChoice = TourModeChoice()
    private let pageCount = 7

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch page {
                case 0: welcome
                case 1: alertPage
                case 2: modePage
                case 3: listsPage
                case 4: controlCenterPage
                case 5: monitorPage
                default: finishPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(page).transition(.opacity)
            Divider()
            HStack(spacing: 10) {
                if page < pageCount - 1 { Button("Skip Tour") { finish() }.buttonStyle(.plain).foregroundStyle(.secondary) }
                Spacer()
                HStack(spacing: 7) {
                    ForEach(0..<pageCount, id: \.self) { i in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { page = i }
                        } label: {
                            Circle().fill(i == page ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
                        }
                        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: tr("Page %lld", i + 1))).accessibilityAddTraits(
                            i == page ? .isSelected : [])
                    }
                }
                Spacer()
                Button {
                    go(-1)
                } label: {
                    Image(systemName: "chevron.left")
                }.disabled(page == 0).accessibilityLabel(Text("Back")).help(Text("Back"))
                if page < pageCount - 1 {
                    Button {
                        go(1)
                    } label: {
                        Label("Next", systemImage: "chevron.right").labelStyle(.titleAndIcon)
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Finish") { finish() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.padding(Theme.Spacing.pt14)
        }.frame(width: 720, height: 500)
    }

    private func go(_ delta: Int) { withAnimation(.easeInOut(duration: 0.2)) { page = min(max(page + delta, 0), pageCount - 1) } }
    private func finish() {
        modeChoice.apply(to: controls)
        settingsStore.settings.general.welcomeShown = true
        dismiss()
    }

    // MARK: pages

    private var welcome: some View {
        VStack(spacing: 18) {
            AppTile(size: 128)
            VStack(spacing: 2) {
                Text("Welcome to").font(.title2)
                Text("OpenConnection").font(.system(size: Theme.FontSize.pt38, weight: .bold))
            }
            Text("OpenConnection shows which programs on your Mac connect to the network, and lets you decide which connections may happen.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 440)
        }.padding(Theme.Spacing.pt24)
    }

    private var alertPage: some View {
        TourPage(
            symbol: "bell.badge", title: "Programs ask first",
            intro: "Most apps connect without asking. OpenConnection shows an alert where you decide to allow or deny the connection.",
            points: [
                ("Choose the scope", "One server, a domain, a port, or everything."),
                ("Choose how long", "Forever, until the program quits, for a time, or Once, which saves nothing."),
                ("See the details", "The address, the program's signature and any warnings.")
            ]
        ) { MockAlert() }
    }

    private var modePage: some View {
        let selected = modeChoice.selected(current: controls.operationMode)
        return VStack(spacing: 16) {
            Image(systemName: "switch.2").font(.system(size: Theme.FontSize.pt44)).foregroundStyle(.tint).accessibilityHidden(true)
            Text("Choose how to begin").font(.title.bold())
            Text("You can change this at any time in the menu bar.").foregroundStyle(.secondary)
            VStack(spacing: 8) {
                ForEach([OperationMode.silentAllow, .interactive], id: \.self) { m in
                    Button {
                        modeChoice.pick(m)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: m == .interactive ? "bell.fill" : "checkmark").font(.system(size: Theme.FontSize.pt16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background((m == .interactive ? Theme.ask : Theme.allow).gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: tr(m == .interactive ? "Show connection alerts" : "Allow connections silently")).font(.headline)
                                Text(
                                    verbatim: tr(
                                        m == .interactive
                                            ? "You answer each new connection yourself."
                                            : "Recommended for new users. Rules and blocklists still apply, and nothing interrupts you.")
                                ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: selected == m ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(
                                selected == m ? Color.accentColor : .secondary)
                        }
                        .padding(Theme.Spacing.pt10).contentShape(Rectangle())
                        .background(
                            selected == m ? Color.accentColor.opacity(0.14) : Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)
                        )
                        .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(selected == m ? Color.accentColor.opacity(0.6) : .clear))
                    }.buttonStyle(.plain).accessibilityAddTraits(selected == m ? .isSelected : [])
                }
            }.frame(maxWidth: 480)
        }.padding(Theme.Spacing.pt24)
    }

    private var listsPage: some View {
        TourPage(
            symbol: "arrow.down.circle", title: "Lists and rule groups",
            intro: "Make rules, group them, and add blocklists.",
            points: [
                ("Blocklists", "Deny known tracking and advertising servers."),
                ("Rule groups", "Bundle rules for a set of programs."),
                ("Online Lists", "Public blocklists from the web, downloaded over HTTPS and kept up to date. Add them with Add List on the Blocklists page.")
            ]
        ) { MockRules() }
    }

    private var controlCenterPage: some View {
        TourPage(
            symbol: "menubar.rectangle", title: "Control Center",
            intro: "Manage and analyze recent network activity, and reach frequently used settings from the menu bar.",
            points: [
                ("Change how new connections are handled", "Operation mode, profile and the network filter."),
                ("See which apps are active", "The last five minutes, by traffic."),
                ("Review recently denied connections", "And allow one for five minutes."),
                ("Quick access", "To the Network Monitor, Rules and Profiles and Settings.")
            ]
        ) { MockControlCenter() }
    }

    private var monitorPage: some View {
        TourPage(
            symbol: "chart.bar.xaxis", title: "Network Monitor", intro: "See what your Mac talks to.",
            points: [
                ("The connection list", "Every app with its connections."),
                ("The world map", "Shows where your apps connect."),
                ("The traffic chart", "Shows data transfers over time.")
            ]
        ) { MockMonitor() }
    }

    private var finishPage: some View {
        VStack(spacing: 18) {
            AppTile(size: 128, badge: "checkmark.circle.fill")
            Text("Ready to go!").font(.system(size: Theme.FontSize.pt34, weight: .bold))
            Text(
                """
                Rules you make appear in the list on the left. New ones can wait under Unapproved until you have looked at them. Live filtering also \
                needs the filter extension to be installed, which you do under Install and Activate.
                """
            )
            .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 460)
        }.padding(Theme.Spacing.pt24)
    }
}

/// Text on the left (heading, introduction, numbered points), a drawing on the right.
private struct TourPage<Art: View>: View {
    let symbol: String
    let title: String
    let intro: String
    let points: [(String, String)]
    @ViewBuilder let art: () -> Art
    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: symbol).font(.system(size: Theme.FontSize.pt34)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(verbatim: tr(title)).font(.largeTitle.bold())
                Text(verbatim: tr(intro)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(points.enumerated()), id: \.offset) { i, p in
                        HStack(alignment: .top, spacing: 10) {
                            Text(verbatim: "\(i + 1)").font(.callout.weight(.bold)).foregroundStyle(.white).frame(width: 22, height: 22).background(
                                Color.orange, in: Circle()
                            ).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: tr(p.0)).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: tr(p.1)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading)
            art().frame(width: 290).accessibilityHidden(true)
        }.padding(.horizontal, Theme.Spacing.pt30).padding(.vertical, Theme.Spacing.pt26)
    }
}

// MARK: drawings (decorative, not interactive)

private struct MockFrame<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8, content: content).padding(Theme.Spacing.pt12)
            .background(.background, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.pt14).strokeBorder(Color.secondary.opacity(0.3)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}
private func placeholderBar(_ width: CGFloat) -> some View { Capsule().fill(Color.secondary.opacity(0.2)).frame(width: width, height: 8) }

private struct MockAlert: View {
    var body: some View {
        MockFrame {
            HStack(spacing: 8) {
                Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Browser").font(.callout.bold())
                    placeholderBar(120)
                }
            }
            Text("Forever").font(.caption).padding(.horizontal, Theme.Spacing.pt8).padding(.vertical, Theme.Spacing.pt3).background(
                .quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.pt5))
            HStack {
                Image(systemName: "circle").foregroundStyle(.secondary)
                Text("Any connection").font(.caption)
            }
            HStack {
                Image(systemName: "largecircle.fill.circle").foregroundStyle(Color.accentColor)
                Text("Only domain").font(.caption)
                placeholderBar(60)
            }
            HStack(spacing: 6) {
                Spacer()
                Text("Deny").font(.caption.weight(.medium)).padding(.horizontal, Theme.Spacing.pt14).padding(.vertical, Theme.Spacing.pt4).background(
                    .quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
                Text("Allow").font(.caption.weight(.medium)).foregroundStyle(.white).padding(.horizontal, Theme.Spacing.pt14).padding(
                    .vertical, Theme.Spacing.pt4
                ).background(
                    Theme.allow, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
            }
        }
    }
}

private struct MockRules: View {
    var body: some View {
        MockFrame {
            ForEach(
                [
                    ("checkmark.circle.fill", Theme.allow, "allow domain example.org"), ("xmark.circle.fill", Theme.deny, "deny domain tracker.example"),
                    ("questionmark.circle.fill", Theme.ask, "ask any outgoing connection")
                ], id: \.2
            ) { s in
                HStack(spacing: 6) {
                    Image(systemName: s.0).foregroundStyle(s.1)
                    Text(verbatim: s.2).font(.caption)
                    Spacer(minLength: 0)
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.indigo)
                Text("Blocklist").font(.caption.weight(.semibold))
                placeholderBar(70)
            }
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").foregroundStyle(.blue)
                Text("Rule group").font(.caption.weight(.semibold))
                placeholderBar(70)
            }
        }
    }
}

private struct MockControlCenter: View {
    private let bars: [(CGFloat, CGFloat)] = [(10, 6), (16, 12), (8, 18), (20, 8), (12, 14), (6, 10), (18, 16), (9, 7), (14, 20), (11, 9), (17, 13), (7, 11)]
    var body: some View {
        MockFrame {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white).frame(width: 24, height: 24).background(
                    Theme.allow.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Operation Mode").font(.caption2).foregroundStyle(.secondary)
                    Text("Silent Allow").font(.caption.weight(.semibold))
                }
                Spacer()
            }
            HStack(alignment: .center, spacing: 3) {
                ForEach(Array(bars.enumerated()), id: \.offset) { _, b in
                    VStack(spacing: 1) {
                        Capsule().fill(Theme.sent).frame(width: 7, height: b.0)
                        Capsule().fill(Theme.received).frame(width: 7, height: b.1)
                    }
                }
            }.frame(maxWidth: .infinity).frame(height: 48)
            HStack {
                placeholderBar(80)
                Spacer()
                Capsule().fill(Theme.received).frame(width: 60, height: 5)
            }
            HStack(spacing: 6) {
                Text("3").font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, Theme.Spacing.pt7).background(Theme.deny, in: Capsule())
                Text("Recently Denied").font(.caption.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MockMonitor: View {
    var body: some View {
        MockFrame {
            ForEach(["Mail", "Browser", "Updater"], id: \.self) { n in
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim: n).font(.caption.weight(.semibold))
                    Spacer()
                    HStack(spacing: 0) {
                        Image(systemName: "xmark").frame(width: 18, height: 14).background(.quaternary)
                        Image(systemName: "checkmark").foregroundStyle(.white).frame(width: 18, height: 14).background(Color.accentColor)
                    }.font(.system(size: Theme.FontSize.pt8, weight: .bold)).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.pt4))
                }
            }
            Divider()
            HStack(spacing: 6) {
                Label("sent", systemImage: "arrow.up").font(.caption2).foregroundStyle(Theme.sent)
                Label("received", systemImage: "arrow.down").font(.caption2).foregroundStyle(Theme.received)
                Spacer()
            }
            Image(systemName: "map").font(.system(size: Theme.FontSize.pt54, weight: .ultraLight)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        }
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
