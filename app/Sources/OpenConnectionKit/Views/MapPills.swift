import SwiftUI
import MapKit

/// How the pills hang from My Location: below it when there is room, else above, and never so far that the last one ends under Apple's logo.
struct PillDock: Equatable {
    let isBelow: Bool
    /// From one pill to the next, in map points.
    let step: Double

    private static let pill: Double = 28
    private static let gap: Double = 6

    /// `y` is My Location, `rect` what the map shows on `height` points of the screen.
    init(at y: Double, in rect: MKMapRect, count: Int, height: Double) {
        let point = rect.height / max(height, 1)
        let below = rect.maxY - y - (Self.pill + AppleMapsCredit.height) * point
        let above = y - rect.minY - (Self.pill + Self.gap) * point
        isBelow = below >= rect.height * 0.2 || below >= above
        let widest = rect.height * 0.12
        step = min(widest, max((Self.pill + Self.gap) * point, (isBelow ? below : above) / Double(max(count, 1))))
    }
}

/// Private Relay or a place without coordinates, as a pill that selects like a pin.
struct MapPill: View, @preconcurrency Equatable {
    let pill: MapScene.Pill
    let rounded: Bool
    let bits: Bool
    let monitor: MonitorScreenModel
    static func == (a: MapPill, b: MapPill) -> Bool { a.pill == b.pill && a.rounded == b.rounded && a.bits == b.bits }

    /// Read here, so that only this pill is made again when it changes.
    private var count: Int { pill.id == MapScene.Pill.relayID ? monitor.privateRelayCount : monitor.geo.place(pill.id)?.connections ?? 0 }
    private var help: String {
        if pill.id == MapScene.Pill.relayID {
            return tr("Connections through iCloud Private Relay. Where they really go is hidden from this Mac. Click to list only them.")
        }
        return monitor.geo.place(pill.id).map { GeoPlaceText.help($0, bytes: ByteFormat.string($0.bytes, bits: bits)) } ?? ""
    }
    private var spoken: String {
        guard pill.id != MapScene.Pill.relayID, let place = monitor.geo.place(pill.id) else {
            return pill.title + ", " + tr("%lld connections", count: count)
        }
        return GeoPlaceText.accessibilityLabel(place, bytes: ByteFormat.string(place.bytes, bits: bits))
    }
    private func pick() {
        if pill.id == MapScene.Pill.relayID {
            monitor.onlyPrivateRelay.toggle()
        } else {
            monitor.geo.toggle(pill.id, extend: NSEvent.modifierFlags.contains(.command))
        }
    }
    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: rounded ? Theme.Radius.pt12 : 0, bottomLeadingRadius: rounded ? Theme.Radius.pt12 : 0,
            bottomTrailingRadius: Theme.Radius.pt12, topTrailingRadius: Theme.Radius.pt12)
    }
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 5) {
                if let symbol = pill.symbol { Image(systemName: symbol).font(.caption) }
                Text(verbatim: pill.title).font(.callout.weight(.semibold)).lineLimit(1)
                Text("\(count)").font(.caption.monospacedDigit()).opacity(0.75)
            }
            .foregroundStyle(.white).padding(.horizontal, rounded ? Theme.Spacing.pt12 : 0).padding(.leading, rounded ? 0 : Theme.Spacing.pt8)
            .padding(.trailing, rounded ? 0 : Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt4)
            .background(pill.isChosen ? Color.accentColor : (pill.isDenied ? Theme.denyFill : Theme.Map.pill), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(rounded ? 0.25 : 0)))
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1).fixedSize()
        }.buttonStyle(.plain).focusable(false)
            .help(help).accessibilityLabel(Text(verbatim: spoken)).accessibilityAddTraits(pill.isChosen ? .isSelected : [])
    }
}
