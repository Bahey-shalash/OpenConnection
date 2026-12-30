import SwiftUI

/// Rows of which one is picked, in the questions. The Tab key and VoiceOver treat them as radio buttons: only the picked row takes the keyboard,
/// and Up and Down pick the row above or below. As one stop for the whole list, VoiceOver said its last row there, whichever was picked.
struct ChoiceRows: View {
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
    }
    let name: LocalizedStringKey
    let rows: [Row]
    let picked: String
    var rowPadding = Theme.Spacing.pt3
    var startsWithKeyboard = false
    let pick: (String) -> Void
    @FocusState private var focused: String?

    /// The row the Tab key stops at.
    static func stop(in rows: [Row], picked: String) -> String? { rows.contains { $0.id == picked } ? picked : rows.first?.id }

    var body: some View {
        let stop = Self.stop(in: rows, picked: picked)
        VStack(alignment: .leading, spacing: 1) {
            ForEach(rows) { row in line(row, isStop: row.id == stop).transition(.card) }
        }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            guard let next = PanelSelection.moved(stop, by: direction == .up ? -1 : 1, in: rows.map(\.id)) else { return }
            pick(next)
        }
        // The keyboard goes along with the choice, and VoiceOver says the row it gets to.
        .onChange(of: picked) { if focused != nil { focused = picked } }
        .onAppear { if startsWithKeyboard { focused = stop } }
        .accessibilityElement(children: .contain).accessibilityLabel(Text(name))
    }
    private func line(_ row: Row, isStop: Bool) -> some View {
        let isPicked = row.id == picked
        return Button {
            pick(row.id)
            focused = row.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isPicked ? "largecircle.fill.circle" : "circle").foregroundStyle(isPicked ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }.padding(.vertical, rowPadding).padding(.horizontal, Theme.Spacing.pt6).contentShape(Rectangle())
                .background(isPicked ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
        }
        // The picked row is the mark of it, so no ring is drawn.
        .buttonStyle(.plain).focusable(isStop).focused($focused, equals: row.id).focusEffectDisabled().accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
