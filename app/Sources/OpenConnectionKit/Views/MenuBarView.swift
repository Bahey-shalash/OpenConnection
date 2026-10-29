import SwiftUI
import Charts
import PolicyCore

/// Menu bar extra label. Reflects filter state, silent mode, a pending alert and, optionally, numeric traffic rate.
public struct MenuBarLabel: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        let cc = model.store.settings.controlCenter
        let symbol: String = {
            if !model.filterEnabled { return cc.inactivityWarning ? "exclamationmark.shield" : "shield.slash" }
            if !model.alerts.pending.isEmpty { return "bell.badge" }
            if model.operationMode != .interactive && cc.silentModeSymbol {
                return model.operationMode == .silentAllow ? "shield.lefthalf.filled" : "shield.checkered"
            }
            return "shield"
        }()
        let flashing =
            cc.flashOnBlocked && (model.monitor.recentlyDenied(now: model.store.now).first.map { model.store.now.timeIntervalSince($0.lastSeen) < 10 } ?? false)
        HStack(spacing: 3) {
            if cc.menuBarStyle == .rates {
                // The symbol only when something needs attention (filter off, an alert, a denial just now).
                if symbol != "shield" && symbol != "shield.lefthalf.filled" && symbol != "shield.checkered" || flashing {
                    Image(systemName: symbol).foregroundStyle(flashing ? .red : .primary)
                }
                let r = MenuBarRates.current(model.monitor.recent, now: model.store.now)
                Image(nsImage: MenuBarRates.image(sent: r.sent, received: r.received, bits: cc.rateUnit == .bits))
            } else {
                Image(systemName: symbol).foregroundStyle(flashing ? .red : .primary)
                if cc.numericRates { Text(rateText).font(.caption.monospacedDigit()) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: statusDescription))
        // The scenes attach the window actions and the model opens the alert window and registers shortcuts at launch. This
        // only repeats the attach, which replaces the actions and starts nothing.
        .task { model.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) }) }
    }
    private var statusDescription: String {
        if !model.filterEnabled { return String(localized: "OpenConnection, network filter off") }
        if !model.alerts.pending.isEmpty { return String(localized: "OpenConnection, connection alert pending") }
        return "OpenConnection, " + model.operationMode.title
    }
    private var rateText: String {
        let r = MenuBarRates.current(model.monitor.recent, now: model.store.now)
        return ByteFormat.string(r.sent + r.received, bits: model.store.settings.controlCenter.rateUnit == .bits) + "/s"
    }
}

/// The menu bar item as in the reference: upload over download in purple and blue, each with a row of level cells.
@MainActor enum MenuBarRates {
    /// Bytes per second in the newest complete bucket of the five-minute series (the last one is still filling while `now`
    /// is inside it).
    static func current(_ points: [ChartPoint], now: Date) -> (sent: UInt64, received: UInt64) {
        guard let last = points.last else { return (0, 0) }
        let step = points.count > 1 ? max(1, last.date.timeIntervalSince(points[points.count - 2].date)) : 10
        let bucket = points.count > 1 && now.timeIntervalSince(last.date) < step ? points[points.count - 2] : last
        return (UInt64(Double(bucket.sent) / step), UInt64(Double(bucket.received) / step))
    }
    /// Brighter than the window colors, for the menu bar's translucent background.
    static let sent = Color(red: 0.86, green: 0.55, blue: 1.0), received = Color(red: 0.45, green: 0.72, blue: 1.0)
    /// Lit cells out of `cells`: logarithmic from 100 B/s (one cell) to 10 MB/s (all).
    static func level(_ rate: UInt64, cells: Int = 6) -> Int {
        guard rate >= 100 else { return 0 }
        return min(cells, max(1, Int((log10(Double(rate)) - 2) / 5 * Double(cells) + 0.5)))
    }
    static func image(sent: UInt64, received: UInt64, bits: Bool) -> NSImage {
        let view = HStack(spacing: 4) {
            VStack(alignment: .trailing, spacing: -1) {
                Text(verbatim: ByteFormat.string(sent, bits: bits) + "/s").foregroundStyle(Self.sent)
                Text(verbatim: ByteFormat.string(received, bits: bits) + "/s").foregroundStyle(Self.received)
            }
            .font(.system(size: 10, weight: .bold).monospacedDigit()).frame(width: 64, alignment: .trailing)
            VStack(spacing: 2) {
                cells(level(sent), Self.sent)
                cells(level(received), Self.received)
            }
        }
        .frame(height: 22)
        let renderer = ImageRenderer(content: view)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = false
        return image
    }
    private static func cells(_ lit: Int, _ tint: Color) -> some View {
        HStack(spacing: 1.5) {
            ForEach(0..<6, id: \.self) { i in RoundedRectangle(cornerRadius: 1).fill(i < lit ? tint : Color.white.opacity(0.28)).frame(width: 3.5, height: 7.5)
            }
        }
    }
}

private enum ControlPage { case home, mode, profile }

/// One row of the mode and profile pickers.
private struct PickerChoice: Identifiable {
    let id: String
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let selected: Bool
    let pick: () -> Void
}

/// Control Center: the panel under the menu bar item. The same view runs detached in its own window.
/// Layout follows the vendor panel (spec section 3.1): quick controls, recent activity with the most active applications,
/// temporary verdicts, recently denied, widgets, footer buttons. Colors and symbols are our own.
public struct MenuBarContent: View {
    @Bindable var model: AppModel
    var detached = false
    @Environment(\.openWindow) private var openWindow
    @State private var page: ControlPage = .home
    /// Changes every second so the panel redraws; the figures themselves read the store's time.
    @State private var now = Date.distantPast
    @State private var editingWidgets = false
    public init(model: AppModel, detached: Bool = false) {
        self.model = model
        self.detached = detached
    }
    private var cc: AppSettings.ControlCenter { model.store.settings.controlCenter }
    private var bits: Bool { cc.rateUnit == .bits }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch page {
            case .home: home
            case .mode:
                picker(
                    title: "Operation Mode",
                    choices: [OperationMode.interactive, .silentAllow, .silentDeny].map { mode in
                        PickerChoice(
                            id: mode.rawValue, symbol: Self.modeSymbol(mode), tint: Self.modeTint(mode), title: mode.title, detail: mode.detail,
                            selected: model.operationMode == mode
                        ) {
                            model.operationMode = mode
                            page = .home
                        }
                    })
            case .profile:
                picker(
                    title: "Active Profile",
                    choices: [
                        PickerChoice(
                            id: "none", symbol: "person.crop.circle.badge.xmark", tint: .gray, title: tr("No Profile"),
                            detail: String(localized: "No profile is active."), selected: model.store.activeProfileID == nil
                        ) {
                            model.activateProfile(nil)
                            page = .home
                        }
                    ]
                        + model.store.profiles.map { p in
                            PickerChoice(
                                id: p.id, symbol: "person.crop.square", tint: .accentColor, title: p.name,
                                detail: String(localized: "Switches to \(p.mode.title)."), selected: model.store.activeProfileID == p.id
                            ) {
                                model.activateProfile(p.id)
                                page = .home
                            }
                        })
            }
        }
        .padding(12).frame(width: 360)
        .onAppear {
            model.monitor.watch()
            Task { await model.monitor.refresh() }
        }.onDisappear { model.monitor.unwatch() }
        .task {
            while !Task.isCancelled {
                now = model.clock.now()
                try? await model.clock.sleep(for: 1)
            }
        }
    }

    private static func modeSymbol(_ mode: OperationMode) -> String {
        mode == .interactive ? "bell.fill" : mode == .silentAllow ? "checkmark" : "hand.raised.fill"
    }
    private static func modeTint(_ mode: OperationMode) -> Color { mode == .interactive ? .orange : mode == .silentAllow ? Theme.allow : Theme.deny }

    // MARK: home

    private var home: some View {
        VStack(alignment: .leading, spacing: 10) {
            banners
            quickControls
            if let note = model.notice { StatusStrip(text: note, symbol: "exclamationmark.circle", tint: .red) }
            if let current = model.alerts.current { pendingStrip(current) }
            activityCard
            temporaryVerdicts
            recentlyDenied
            if let e = model.verdicts.lastError { StatusStrip(text: e, symbol: "exclamationmark.circle", tint: .red) }
            DashboardView(model: model, editing: $editingWidgets)
            footer
        }
    }

    @ViewBuilder private var banners: some View {
        if !(model.activation.state(.filterExtension).isActive && model.activation.state(.policyDaemon).isActive) {
            StatusStrip(text: tr("The network filter is not running. Showing policy state only."), symbol: "info.circle", tint: .orange)
        }
        if model.service.configured && !model.service.authenticated && !model.service.busy {
            StatusStrip(text: String(localized: "The policy service is not connected: \(model.service.status)"), symbol: "exclamationmark.triangle", tint: .red)
        }
    }

    // MARK: quick controls

    /// As in the reference: the operation mode as one large card and, beside it, a square button for the network filter.
    private var quickControls: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                wideTile(
                    title: "Operation Mode", value: model.operationMode.title, symbol: Self.modeSymbol(model.operationMode),
                    tint: Self.modeTint(model.operationMode), chevron: false
                ) { page = .mode }
                filterButton
            }
            HStack(spacing: 8) {
                if !model.store.profiles.isEmpty {
                    wideTile(
                        title: "Profile", value: model.activeProfileName, symbol: "person.crop.square",
                        tint: model.store.activeProfileID != nil ? .accentColor : .gray, chevron: false
                    ) { page = .profile }
                    .disabled(!model.store.settings.security.allowProfileSwitching)
                }
                telemetryRow
                if model.store.rules.contains(where: { $0.playSound == true }) {
                    let on = model.store.settings.notifications.enablePlaySoundRules
                    iconTile(
                        symbol: on ? "speaker.wave.2.fill" : "speaker.slash.fill", tint: on ? .accentColor : .gray,
                        label: tr("Sound") + ": " + (on ? tr("On") : tr("Off")), hint: String(localized: "Turn sound rules on or off")
                    ) { model.store.settings.notifications.enablePlaySoundRules.toggle() }
                }
            }
        }
    }

    /// The master switch: blue while every connection is checked, grey when the filter is off.
    private var filterButton: some View {
        Button {
            model.filterEnabled.toggle()
        } label: {
            Image(systemName: model.filterEnabled ? "network.badge.shield.half.filled" : "network.slash").font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34).background((model.filterEnabled ? Color.accentColor : Color.gray).gradient, in: RoundedRectangle(cornerRadius: 9))
                .padding(8).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(
            model.filterEnabled
                ? "Network filter on: every connection is checked. Click to turn it off." : "Network filter off: nothing is filtered. Click to turn it on."
        )
        .accessibilityLabel(Text("Network Filter")).accessibilityValue(Text(model.filterEnabled ? "On" : "Off")).accessibilityAddTraits(.isToggle)
    }

    /// Built-in telemetry lists: how many are blocking. Opens the Blocklists section of the main window.
    @ViewBuilder private var telemetryRow: some View {
        let installed = BuiltInBlocklists.catalogue.compactMap { model.store.builtInGroup($0.id) }
        let on = installed.filter(\.enabled).count
        Button {
            model.navigation = NavigationRequest(target: .overview)
            openWindow(id: "main")
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on > 0 ? "eye.slash.fill" : "eye.slash").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background((on > 0 ? Color.red : Color.gray).gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Telemetry Blocking").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(verbatim: installed.isEmpty ? tr("No lists added yet") : String(localized: "\(on) of \(installed.count) lists")).font(
                        .callout.weight(.semibold)
                    ).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(Text("Open the Blocklists section to switch lists on or off, per profile"))
    }

    private func wideTile(title: String, value: String, symbol: String, tint: Color, chevron: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(tint.gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: tr(title)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(verbatim: value).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if chevron { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: tr(title) + ": " + value))
    }

    private func iconTile(symbol: String, tint: Color, label: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(tint.gradient, in: RoundedRectangle(cornerRadius: 8))
                .padding(8).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(Text(verbatim: hint)).accessibilityLabel(Text(verbatim: label))
    }

    private func pendingStrip(_ current: AlertRequest) -> some View {
        Button {
            openWindow(id: "alert")
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bell.badge.fill").foregroundStyle(Theme.ask)
                Text(verbatim: String(localized: "\(model.alerts.pending.count) pending: \(current.processName) → \(current.displayHost)")).font(
                    .callout.weight(.medium)
                ).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7).background(Theme.ask.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(Text("Open the connection alert"))
    }

    // MARK: activity

    /// Five minutes of traffic: sent above the axis, received below, denied connections as red marks along the axis; the most
    /// active applications of the same period underneath, each with a bar split into sent and received.
    private var activityCard: some View {
        let apps = model.monitor.topApps(now: model.store.now)
        return VStack(alignment: .leading, spacing: 8) {
            chart
            if !apps.isEmpty {
                Divider()
                let peak = max(apps.map(\.total).max() ?? 1, 1)
                ForEach(apps) { a in appRow(a, peak: peak) }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }

    private func appRow(_ a: MonitorRow, peak: UInt64) -> some View {
        HStack(spacing: 10) {
            Group {
                if let path = a.subtitle, let icon = IconCache.icon(forExecutable: path) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "terminal").font(.system(size: 11, weight: .medium)).foregroundStyle(.white).frame(
                        maxWidth: .infinity, maxHeight: .infinity
                    ).background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: 5))
                }
            }.frame(width: 22, height: 22)
            Text(verbatim: a.title).font(.callout).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: ByteFormat.string(a.total, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                TrafficBar(sent: a.sent, received: a.received, peak: peak).frame(width: 110, height: 5)
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Deny for 5 Minutes") { if let p = model.monitor.records(for: a).first?.processPath { model.verdicts.denyTemporarily(processPath: p) } }
            Button("Show in Network Monitor") { openWindow(id: "monitor") }
            Button("Show Rules") {
                model.showRules(for: a.title)
                openWindow(id: "main")
            }
        }
    }

    /// Five minutes in thirty slots, as in the reference: sent rises from the middle line in purple, received falls in blue,
    /// each slot on a faint column; the largest values are written at the top and bottom.
    @ViewBuilder private var chart: some View {
        let points = Array(model.monitor.recent.suffix(30))
        let showRates = cc.ratesAboveChart
        if showRates == .always || (showRates == .automatic && cc.menuBarStyle == .symbol && !cc.numericRates), points.last != nil {
            let r = MenuBarRates.current(model.monitor.recent, now: model.store.now)
            HStack(spacing: 10) {
                Label {
                    Text(verbatim: ByteFormat.string(r.sent, bits: bits) + "/s").monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.up").foregroundStyle(Theme.sent)
                }
                Label {
                    Text(verbatim: ByteFormat.string(r.received, bits: bits) + "/s").monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.down").foregroundStyle(Theme.received)
                }
            }.font(.caption.weight(.medium)).labelStyle(.titleAndIcon)
        }
        let topSent = points.map(\.sent).max() ?? 0
        let topReceived = points.map(\.received).max() ?? 0
        let peak = Double(max(topSent, topReceived, 1))
        GeometryReader { g in
            let slots = 30
            let w = g.size.width / CGFloat(slots)
            let mid = g.size.height / 2
            let half = mid - 6
            ZStack(alignment: .topLeading) {
                ForEach(0..<slots, id: \.self) { i in
                    Capsule().fill(Color.secondary.opacity(0.10)).frame(width: max(2, w - 4), height: g.size.height).offset(x: CGFloat(i) * w + 2)
                    let index = i - (slots - points.count)
                    if index >= 0 {
                        let p = points[index]
                        let up = p.sent == 0 ? 0 : max(4, CGFloat(Double(p.sent) / peak) * half)
                        let down = p.received == 0 ? 0 : max(4, CGFloat(Double(p.received) / peak) * half)
                        Capsule().fill(Theme.sent).frame(width: max(2, w - 4), height: up).offset(x: CGFloat(i) * w + 2, y: mid - up)
                        Capsule().fill(Theme.received).frame(width: max(2, w - 4), height: down).offset(x: CGFloat(i) * w + 2, y: mid)
                        if p.denied > 0 { Circle().fill(Theme.deny).frame(width: 5, height: 5).offset(x: CGFloat(i) * w + w / 2 - 2.5, y: mid - 2.5) }
                    }
                }
                if topSent > 0 { peakLabel(topSent, Theme.sent).offset(x: 4, y: 4) }
                if topReceived > 0 { peakLabel(topReceived, Theme.received).offset(x: 4, y: g.size.height - 22) }
                if points.isEmpty { Text("No network traffic").font(.caption).foregroundStyle(.secondary).frame(width: g.size.width, height: g.size.height) }
            }
        }
        .frame(height: 130)
        .accessibilityElement(children: .ignore).accessibilityLabel(Text("Recent Network Activity"))
        .accessibilityValue(
            Text(
                verbatim: String(
                    localized: "Sent \(ByteFormat.string(topSent, bits: bits)), received \(ByteFormat.string(topReceived, bits: bits)) at most per interval")))
        HStack {
            Text("5 minutes ago")
            Spacer()
            Text("now")
        }.font(.caption2).foregroundStyle(.tertiary)
    }
    private func peakLabel(_ value: UInt64, _ tint: Color) -> some View {
        Text(verbatim: ByteFormat.string(value, bits: bits)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2).background(tint.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
    }

    // MARK: temporary verdicts and recently denied

    @ViewBuilder private var temporaryVerdicts: some View {
        let temporary = model.verdicts.active
        if !temporary.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Temporarily Allowed and Denied").font(.caption).foregroundStyle(.secondary)
                ForEach(temporary) { v in
                    HStack(spacing: 8) {
                        VerdictGlyph(action: v.action, size: 14)
                        Text(verbatim: v.title).font(.callout).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(verbatim: countdown(v.remaining(at: model.store.now))).font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(
                            v.action.tint
                        )
                        .padding(.horizontal, 7).padding(.vertical, 2).background(v.action.tint.opacity(0.18), in: Capsule())
                        Button {
                            model.verdicts.cancel(v.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).help(Text("Cancel Timer")).accessibilityLabel(Text("Cancel Timer"))
                    }
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        }
    }

    private var recentlyDenied: some View {
        let denied = model.monitor.recentlyDenied(now: model.store.now)
        let expanded = cc.recentlyDeniedExpanded
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { model.store.settings.controlCenter.recentlyDeniedExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: "\(denied.count)").font(.callout.monospacedDigit().weight(.bold)).foregroundStyle(denied.isEmpty ? Color.secondary : .white)
                        .frame(minWidth: 24).padding(.horizontal, 4).padding(.vertical, 2).background(
                            denied.isEmpty ? AnyShapeStyle(Color.secondary.opacity(0.2)) : AnyShapeStyle(Theme.deny), in: Capsule())
                    Text("Recently Denied").font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityValue(Text(expanded ? "Expanded" : "Collapsed"))
            if expanded {
                if denied.isEmpty {
                    Text("None within the last 5 minutes").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(denied.prefix(5)) { r in deniedRow(r) }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }

    private func deniedRow(_ r: MonitorConnection) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: r.processName).font(.caption.weight(.semibold)).lineLimit(1)
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
            Text(verbatim: r.displayHost).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Menu {
                Button("Allow for 5 Minutes") { model.verdicts.allowTemporarily(connection: r) }
                Button("Copy Domain") { copy(r.domain ?? r.host ?? r.remoteAddress) }
                Button("Copy IP Address") { copy(r.remoteAddress) }
                Button("Show in Network Monitor") { openWindow(id: "monitor") }
                Button("Show Rules") {
                    model.showRules(for: r.processName)
                    openWindow(id: "main")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(Text(verbatim: String(localized: "Actions for \(r.processName)")))
        }
    }

    // MARK: footer and pickers

    private var footer: some View {
        HStack(spacing: 4) {
            Text(verbatim: "OpenConnection " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")).font(
                .callout.weight(.medium)
            ).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !detached { footerButton("rectangle.on.rectangle", "Detach into a window that stays open") { openWindow(id: "controlcenter") } }
            footerButton(editingWidgets ? "checkmark.square" : "square.grid.2x2", editingWidgets ? "Done" : "Edit Widgets…") { editingWidgets.toggle() }
            footerButton("waveform.path.ecg", "Network Monitor…") { openWindow(id: "monitor") }
            footerButton("list.bullet.rectangle", "Rules and Profiles…") { openWindow(id: "main") }
            SettingsLink { footerIcon("gearshape") }.buttonStyle(.plain).help(Text("Settings…")).accessibilityLabel(Text("Settings…"))
            footerButton("power", "Quit OpenConnection") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        }
        .padding(.top, 2)
    }
    private func footerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).frame(width: 28, height: 24).contentShape(Rectangle())
    }
    private func footerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { footerIcon(symbol) }.buttonStyle(.plain).help(Text(verbatim: tr(label))).accessibilityLabel(Text(verbatim: tr(label)))
    }

    private func picker(title: String, choices: [PickerChoice]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    page = .home
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(.tint).keyboardShortcut(.cancelAction)
                Spacer()
                Text(verbatim: tr(title)).font(.headline)
                Spacer()
                Color.clear.frame(width: 44, height: 1)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(choices) { c in
                        Button(action: c.pick) {
                            HStack(spacing: 10) {
                                Image(systemName: c.symbol).font(.system(size: 14, weight: .bold)).foregroundStyle(.white).frame(width: 30, height: 30)
                                    .background(c.tint.gradient, in: RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(verbatim: c.title).font(.callout.weight(.semibold)).lineLimit(1)
                                    Text(verbatim: c.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                if c.selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint) }
                            }
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            .background(
                                c.selected ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(Theme.panelBackground),
                                in: RoundedRectangle(cornerRadius: Theme.cardCorner))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(c.selected ? .isSelected : [])
                    }
                }
            }.frame(maxHeight: 360)
        }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    private func countdown(_ t: TimeInterval) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
}

/// One-line notice with a tinted background.
private struct StatusStrip: View {
    let text: String
    let symbol: String
    let tint: Color
    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.caption).foregroundStyle(tint).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Horizontal bar whose length is the application's share of the busiest one, split into sent and received.
private struct TrafficBar: View {
    let sent: UInt64
    let received: UInt64
    let peak: UInt64
    var body: some View {
        GeometryReader { g in
            let total = max(sent + received, 1)
            let width = max(g.size.width * Double(sent + received) / Double(max(peak, 1)), (sent + received) > 0 ? 4 : 0)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.sent).frame(width: width * Double(sent) / Double(total))
                    Rectangle().fill(Theme.received).frame(width: width * Double(received) / Double(total))
                }.clipShape(Capsule()).frame(width: width, alignment: .leading)
            }
        }.accessibilityHidden(true)
    }
}
