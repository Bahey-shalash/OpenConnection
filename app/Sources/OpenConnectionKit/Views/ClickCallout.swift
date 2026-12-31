import SwiftUI

/// Under the octopus right after a click turned protection off, or ended Block Everything: says so, and offers the way back. A click can be a
/// slip, and one that goes unnoticed leaves the Mac open. It leaves by itself, but not from under the pointer.
struct ClickCallout: View {
    @Environment(HomeModel.self) private var home
    @Environment(QuickControls.self) private var controls
    @Environment(MonitorScreenModel.self) private var monitor
    /// What the click did.
    let answer: MenuBarModel.Answer
    let close: () -> Void
    @State private var isPointedAt = false
    /// Seconds to read it and decide, and to read the answer to a choice.
    static let stay: TimeInterval = 8, stayAfterChoice: TimeInterval = 3
    private var unblocked: Bool { answer == .unblock }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                OctopusMark().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    StateWord(unblocked ? tr("Connections get through again") : home.headline).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(verbatim: explanation).font(.callout).foregroundStyle(.secondary).contentTransition(.opacity)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if unblocked {
                    Button("Block Again") { controls.blockAllTraffic = true }.buttonStyle(.borderedProminent).fixedSize()
                } else {
                    Button("Turn On") { controls.filterEnabled = true }.buttonStyle(.borderedProminent).fixedSize()
                }
            }
            PauseChoice()
        }
        .padding(Theme.Spacing.pt14).frame(width: 340).motion(.standard, value: controls.resumesAt).onHover { isPointedAt = $0 }
        .task(id: [isPointedAt ? 1 : 0, controls.resumesAt?.timeIntervalSince1970 ?? 0]) {
            guard !isPointedAt || controls.resumesAt != nil else { return }
            let seconds = controls.resumesAt == nil ? Self.stay : Self.stayAfterChoice
            if (try? await monitor.feed.clock.sleep(for: seconds)) != nil { close() }
        }
    }
    private var explanation: String {
        if unblocked { return tr("Your rules decide again.") }
        return controls.resumesAt == nil ? tr("Nothing is checked now.") : home.explanation
    }
}
