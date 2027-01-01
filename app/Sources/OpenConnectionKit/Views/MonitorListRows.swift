import SwiftUI
import PolicyCore

/// Search field with the incoming and denied filters and the time-range button, as one rounded bar.
struct FilterBar: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var focus: FocusState<MonitorKeyboardFocus?>.Binding
    var body: some View {
        @Bindable var monitor = monitor
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search", text: $monitor.search).textFieldStyle(.plain).focused(focus, equals: .search).accessibilityLabel("Search connections")
                .onExitCommand {
                    if monitor.search.isEmpty { focus.wrappedValue = .list } else { monitor.search = "" }
                }
                .onSubmit { focus.wrappedValue = .list }
                .background {
                    // Command-F goes to the search field, as everywhere on the Mac.
                    Button("Search") { focus.wrappedValue = .search }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
                }
            if !monitor.search.isEmpty {
                Button {
                    monitor.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).help("Clear Search").accessibilityLabel("Clear Search")
            }
            Divider().frame(height: 16)
            toggle("arrow.down.left", "Only show incoming connections", on: monitor.filter == .incoming) { monitor.toggleFilter(.incoming) }
            toggle("xmark.rectangle", "Only show blocked connections", on: monitor.filter == .denied) { monitor.toggleFilter(.denied) }
            Divider().frame(height: 16)
            Menu {
                Picker("Time range", selection: Binding(get: { monitor.range }, set: { monitor.range = $0 })) {
                    ForEach(MonitorRange.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                Label(monitor.range.short, systemImage: "clock").labelStyle(.titleAndIcon)
            }
            .menuStyle(.borderlessButton).fixedSize().help("Select displayed time range").accessibilityLabel(Text("Time range: \(monitor.range.title)"))
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt6)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.2)))
        .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt10)
    }
    private func toggle(_ symbol: String, _ help: LocalizedStringKey, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: Theme.FontSize.pt13, weight: .medium)).frame(width: 26, height: 22)
                .foregroundStyle(on ? Color.white : .secondary).background(
                    on ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(Text(help)).accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }
}

private extension MonitorRange {
    /// The label of the time-range button ("1h").
    var short: String {
        switch self {
        case .fiveMinutes: "5m"
        case .hour: "1h"
        case .day: "24h"
        case .week: "7d"
        case .month: "30d"
        case .year: "1y"
        case .all: tr("All")
        }
    }
}

/// When a row was busy over the time range, as in the reference: one thin column per bucket, sent (purple) above the
/// middle line and received (blue) below, on a logarithmic scale shared by every row.
private struct ActivityStrip: View {
    let sent: [UInt64], received: [UInt64], peak: UInt64
    let totalSent: UInt64, totalReceived: UInt64
    let bits: Bool
    var body: some View {
        // Shapes and not a `Canvas`: one in every row took 200 to 300 MB of graphics memory for a moment with each poll.
        ZStack {
            Rectangle().fill(.secondary.opacity(0.10))
            Bars(values: sent, peak: peak, pointUp: true).fill(Theme.sent)
            Bars(values: received, peak: peak, pointUp: false).fill(Theme.received)
        }
        .frame(width: 48, height: 16).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.pt3))
        .help("↑ \(ByteFormat.string(totalSent, bits: bits))  ↓ \(ByteFormat.string(totalReceived, bits: bits))")
    }
}
/// One bar for each step of time, from the middle up or down.
private struct Bars: Shape {
    let values: [UInt64], peak: UInt64
    let pointUp: Bool
    func path(in rect: CGRect) -> Path {
        let step = rect.width / CGFloat(max(values.count, 1))
        let middle = rect.midY
        return Path { path in
            for (i, value) in values.enumerated() where value > 0 && peak > 0 {
                let height = max(1, CGFloat(log1p(Double(value)) / log1p(Double(peak))) * (rect.height / 2 - 0.5))
                path.addRect(CGRect(x: CGFloat(i) * step + 0.5, y: pointUp ? middle - height : middle, width: max(1, step - 1), height: height))
            }
        }
    }
}

/// One line of the connection list: disclosure, icon, name, traffic bars and the allow / deny chip.
struct ConnectionListRow: View, @preconcurrency Equatable {
    let row: MonitorRow
    let depth: Int
    let expanded: Bool
    let peak: UInt64
    let bits: Bool
    /// Off in a narrow list, where the name needs the room.
    var showsBars = true
    /// The map is following this row: a binoculars mark after the name, as in the reference.
    var onMap = false
    /// The verdict a person gave here a moment ago.
    var given: Action?
    /// Off while the rules are locked: the chip shows what happened and takes no press.
    var canDecide = true
    let toggle: () -> Void
    let verdict: (Bool) -> Void
    static let indent: CGFloat = 16
    static func == (a: ConnectionListRow, b: ConnectionListRow) -> Bool {
        a.row == b.row && a.depth == b.depth && a.expanded == b.expanded && a.peak == b.peak && a.bits == b.bits && a.showsBars == b.showsBars
            && a.onMap == b.onMap && a.given == b.given && a.canDecide == b.canDecide
    }
    private var expandable: Bool { row.children?.isEmpty == false }
    /// Whether the rows under it show.
    private var spokenFold: String { expandable ? ", " + (expanded ? tr("Expanded") : tr("Collapsed")) : "" }
    /// The verdict given here, else what happened at the time: all allowed, all denied, or mixed (neither half lit).
    private var allowed: Bool? { given.map { $0 == .allow } ?? row.uniformOutcome }
    private var claim: String { row.reported.map { tr("%@, not confirmed", $0) + ", " } ?? "" }
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(depth) * Self.indent, height: 1)
            Button(action: toggle) {
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary).rotationEffect(.degrees(expanded ? 90 : 0)).frame(
                    width: 12, height: 20
                ).contentShape(Rectangle())
            }.buttonStyle(.plain).focusable(false).opacity(expandable ? 1 : 0).disabled(!expandable)
            EntityIcon(level: row.level, path: row.subtitle, size: depth == 0 ? 20 : 16)
            HStack(spacing: 4) {
                Text(row.title).font(.system(size: depth == 0 ? Theme.FontSize.pt13_5 : Theme.FontSize.pt12_5, weight: depth == 0 ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.middle)
                if let name = row.reported {
                    Text(verbatim: tr("%@, not confirmed", name)).font(.caption).foregroundStyle(Theme.ask).lineLimit(1).truncationMode(.middle)
                }
                if row.connections > 1 { Text("(\(row.connections))").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if onMap {
                    Image(systemName: "binoculars.fill").font(.caption).foregroundStyle(.secondary).help("The map shows where these connections went")
                }
            }
            Spacer(minLength: 6)
            if showsBars {
                ActivityStrip(
                    sent: row.activitySent, received: row.activityReceived, peak: peak, totalSent: row.sent, totalReceived: row.received, bits: bits)
            }
            AllowDenyChip(allowed: allowed, onChange: canDecide ? verdict : nil)
                .motion(.lively, value: allowed).help("Allow or block permanently")
        }
        .frame(height: 24)
        // Its buttons are for the pointer. As three stops for the Tab key in each row they kept the keyboard in the list for good; the arrow keys
        // fold a row, and the inspector allows and blocks.
        // One element: read piece by piece, the row said its traffic twice and "Expand, button" between the name and the numbers.
        .accessibilityElement(children: .ignore)
        // All of it is the label: of a table cell VoiceOver does not say the value.
        .accessibilityLabel(Text(verbatim: row.title + ", " + claim + row.spokenFacts(outcome: allowed, isOnMap: onMap, bits: bits) + spokenFold))
        .accessibilityActions {
            if expandable { Button(expanded ? "Collapse" : "Expand", action: toggle) }
            if canDecide {
                Button("Allow Permanently") { verdict(true) }
                Button("Block Permanently") { verdict(false) }
            }
        }
    }
}

/// Traffic that was hidden from the monitor, summed into one line.
struct HiddenRow: View {
    let connections: UInt64, sent: UInt64, received: UInt64
    let bits: Bool
    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 12, height: 1)
            Image(systemName: "eye.slash").font(.caption).foregroundStyle(.white).frame(width: 20, height: 20).background(
                Color.gray.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt5)
            ).accessibilityHidden(true)
            Text("Hidden Connections").font(.system(size: Theme.FontSize.pt13_5, weight: .semibold)).lineLimit(1)
            if connections > 0 { Text("(\(connections))").font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6)
            Text(ByteFormat.string(sent + received, bits: bits)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(height: 24).accessibilityElement(children: .combine)
    }
}
