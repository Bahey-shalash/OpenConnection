import SwiftUI
import PolicyCore

/// Menu bar extra label. Reflects filter state, silent mode, a pending alert and, optionally, numeric traffic rate.
public struct MenuBarLabel: View {
    @Environment(QuickControls.self) private var controls
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(Navigator.self) private var navigator
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(HomeModel.self) private var home
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    /// The denial whose flash is over. On a quiet Mac nothing else would draw the item again, and the crossed shield would stay.
    @State private var flashed: Date?
    public var body: some View {
        let cc = settingsStore.settings.controlCenter
        let denial = home.lastUnexpectedDenial(now: repository.now)
        let status = MenuBarStatus(
            protection: controls.protection, inactivityWarning: cc.inactivityWarning, hasPendingAlert: !alerts.queue.pending.isEmpty,
            operationMode: controls.operationMode, silentModeSymbol: cc.silentModeSymbol, flashOnBlocked: cc.flashOnBlocked,
            lastDeniedAt: denial == flashed ? nil : denial, now: repository.now,
            everythingBlocked: controls.everythingBlocked)
        picture(status, cc)
            .onChange(of: [home.headline, spokenName(status, cc)], initial: true) { _, words in
                Task { MenuBarItemMenu.describe(tip: words[0], name: words[1]) }
            }
            .task(id: denial) {
                guard let denial, (try? await monitor.feed.clock.sleep(for: MenuBarStatus.flashSeconds)) != nil else { return }
                flashed = denial
            }
            // The scenes attach the window actions and the model opens the alert window and registers shortcuts at launch. This
            // only repeats the attach, which replaces the actions and starts nothing.
            .task { navigator.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) }) }
    }
    /// Always one picture: of several, macOS shows the first and leaves out the others.
    @ViewBuilder private func picture(_ status: MenuBarStatus, _ cc: AppSettings.ControlCenter) -> some View {
        if cc.menuBarStyle == .rates {
            let r = MenuBarRates.current(monitor.feed.recent, now: repository.now)
            Image(
                nsImage: MenuBarRates.image(
                    sent: r.sent, received: r.received, bits: cc.rateUnit == .bits, warning: status.showsSymbol(besideRates: true) ? status.drawnSymbol : nil))
        } else if cc.numericRates {
            Image(nsImage: MenuBarRates.image(symbol: status.drawnSymbol, total: rateText))
        } else {
            Image(systemName: status.drawnSymbol)
        }
    }
    private func spokenName(_ status: MenuBarStatus, _ cc: AppSettings.ControlCenter) -> String {
        status.accessibilityDescription + (cc.menuBarStyle == .rates || cc.numericRates ? ", " + rateText : "")
    }
    private var rateText: String {
        let r = MenuBarRates.current(monitor.feed.recent, now: repository.now)
        return ByteFormat.string(r.sent + r.received, bits: settingsStore.settings.controlCenter.rateUnit == .bits) + "/s"
    }
}

extension MenuBarStatus {
    /// The symbol as drawn. A flash changes its shape too, so that it does not depend on seeing red: the calm shield gets a cross,
    /// and a symbol that already says something turns from outline to filled or back.
    var drawnSymbol: String {
        guard flashing else { return symbol }
        if ["shield", "shield.lefthalf.filled", "shield.checkered"].contains(symbol) { return "xmark.shield.fill" }
        return symbol.hasSuffix(".fill") ? String(symbol.dropLast(".fill".count)) : symbol + ".fill"
    }
}

/// The traffic speed in the menu bar: upload over download, each with a row of level cells. A template image, so macOS draws it in the menu
/// bar's own colour on a light and on a dark one.
@MainActor enum MenuBarRates {
    /// Bytes per second in the newest complete bucket of the five-minute series (the last one is still filling while `now`
    /// is inside it).
    static func current(_ points: [ChartPoint], now: Date) -> (sent: UInt64, received: UInt64) {
        guard let last = points.last else { return (0, 0) }
        let step = points.count > 1 ? max(1, last.date.timeIntervalSince(points[points.count - 2].date)) : 10
        let bucket = points.count > 1 && now.timeIntervalSince(last.date) < step ? points[points.count - 2] : last
        return (UInt64(Double(bucket.sent) / step), UInt64(Double(bucket.received) / step))
    }
    /// Lit cells out of `cells`: logarithmic from 100 B/s (one cell) to 10 MB/s (all).
    static func level(_ rate: UInt64, cells: Int = 6) -> Int {
        guard rate >= 100 else { return 0 }
        return min(cells, max(1, Int((log10(Double(rate)) - 2) / 5 * Double(cells) + 0.5)))
    }
    /// What the item shows.
    private struct Shown: Equatable {
        var symbol: String?
        var figures: [String]
        var levels: [Int] = []
        let scale = NSScreen.main?.backingScaleFactor ?? 2
    }
    private static var last: (shown: Shown, image: NSImage)?
    /// Upload over download. A `warning` takes the place of the level cells while there is one, so that the item keeps its width and the items beside
    /// it stay where they are.
    static func image(sent: UInt64, received: UInt64, bits: Bool, warning: String? = nil) -> NSImage {
        let figures = ["↑ " + ByteFormat.string(sent, bits: bits) + "/s", "↓ " + ByteFormat.string(received, bits: bits) + "/s"]
        return kept(Shown(symbol: warning, figures: figures, levels: [level(sent), level(received)])) { shown in
            HStack(spacing: 4) {
                VStack(alignment: .trailing, spacing: -1) { ForEach(shown.figures, id: \.self) { Text(verbatim: $0) } }
                    .font(.system(size: Theme.FontSize.pt10, weight: .bold).monospacedDigit()).frame(width: 74, alignment: .trailing)
                VStack(spacing: 2) { ForEach(shown.levels.indices, id: \.self) { cells(shown.levels[$0]) } }
                    .opacity(shown.symbol == nil ? 1 : 0).overlay { if let symbol = shown.symbol { drawn(symbol) } }
            }
        }
    }
    /// One figure beside the shield, with room for the longest.
    static func image(symbol: String, total: String) -> NSImage {
        kept(Shown(symbol: symbol, figures: [total])) { shown in
            HStack(spacing: 4) {
                drawn(symbol).frame(width: 18)
                Text(verbatim: total).font(.system(size: Theme.FontSize.pt10).monospacedDigit()).frame(width: 62, alignment: .leading)
            }
        }
    }
    private static func drawn(_ symbol: String) -> some View { Image(systemName: symbol).font(.system(size: Theme.FontSize.pt15)) }
    /// The item is asked for every few seconds, all day, and on a quiet Mac it mostly shows the same: then the last picture is used again.
    private static func kept(_ shown: Shown, draw: (Shown) -> some View) -> NSImage {
        if let last, last.shown == shown { return last.image }
        let image = render(draw(shown).frame(height: 22), scale: shown.scale)
        last = (shown, image)
        return image
    }
    private static func render(_ view: some View, scale: CGFloat) -> NSImage {
        let renderer = ImageRenderer(content: view.foregroundStyle(.black))
        renderer.scale = scale
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        return image
    }
    private static func cells(_ lit: Int) -> some View {
        HStack(spacing: 1.5) {
            ForEach(0..<6, id: \.self) { i in
                RoundedRectangle(cornerRadius: Theme.Radius.pt1).fill(Color.black.opacity(i < lit ? 1 : 0.28)).frame(width: 3.5, height: 7.5)
            }
        }
    }
}
