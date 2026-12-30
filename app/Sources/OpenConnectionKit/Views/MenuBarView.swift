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
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    public var body: some View {
        let cc = settingsStore.settings.controlCenter
        let status = MenuBarStatus(
            protection: controls.protection, inactivityWarning: cc.inactivityWarning, hasPendingAlert: !alerts.queue.pending.isEmpty,
            operationMode: controls.operationMode, silentModeSymbol: cc.silentModeSymbol, flashOnBlocked: cc.flashOnBlocked,
            lastDeniedAt: monitor.recentlyDenied(now: repository.now).first?.lastSeen, now: repository.now,
            everythingBlocked: controls.everythingBlocked)
        HStack(spacing: 3) {
            if cc.menuBarStyle == .rates {
                // The symbol only when something needs attention (filter off, an alert, a denial just now).
                if status.showsSymbol(besideRates: true) {
                    Image(systemName: status.drawnSymbol).foregroundStyle(status.flashing ? Theme.deny : .primary)
                }
                let r = MenuBarRates.current(monitor.feed.recent, now: repository.now)
                Image(nsImage: MenuBarRates.image(sent: r.sent, received: r.received, bits: cc.rateUnit == .bits))
            } else {
                Image(systemName: status.drawnSymbol).foregroundStyle(status.flashing ? Theme.deny : .primary)
                if cc.numericRates { Text(rateText).font(.caption.monospacedDigit()) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: status.accessibilityDescription))
        .accessibilityValue(Text(verbatim: cc.menuBarStyle == .rates || cc.numericRates ? rateText : ""))
        // The scenes attach the window actions and the model opens the alert window and registers shortcuts at launch. This
        // only repeats the attach, which replaces the actions and starts nothing.
        .task { navigator.attachWindows(open: { openWindow(id: $0) }, dismiss: { dismissWindow(id: $0) }) }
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
        let sent, received: String
        let sentLevel, receivedLevel: Int
        let scale: CGFloat
    }
    private static var last: (shown: Shown, image: NSImage)?
    /// The item is asked for every few seconds, all day, and on a quiet Mac it mostly shows the same: then the last picture is used again.
    static func image(sent: UInt64, received: UInt64, bits: Bool) -> NSImage {
        let shown = Shown(
            sent: "↑ " + ByteFormat.string(sent, bits: bits) + "/s", received: "↓ " + ByteFormat.string(received, bits: bits) + "/s",
            sentLevel: level(sent), receivedLevel: level(received), scale: NSScreen.main?.backingScaleFactor ?? 2)
        if let last, last.shown == shown { return last.image }
        let image = draw(shown)
        last = (shown, image)
        return image
    }
    private static func draw(_ shown: Shown) -> NSImage {
        let view = HStack(spacing: 4) {
            VStack(alignment: .trailing, spacing: -1) {
                Text(verbatim: shown.sent)
                Text(verbatim: shown.received)
            }
            .font(.system(size: Theme.FontSize.pt10, weight: .bold).monospacedDigit()).frame(width: 74, alignment: .trailing)
            VStack(spacing: 2) {
                cells(shown.sentLevel)
                cells(shown.receivedLevel)
            }
        }
        .foregroundStyle(.black).frame(height: 22)
        let renderer = ImageRenderer(content: view)
        renderer.scale = shown.scale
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
