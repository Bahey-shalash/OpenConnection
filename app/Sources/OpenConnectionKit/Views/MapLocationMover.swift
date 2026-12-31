import SwiftUI

/// My Location picked up: a pin over the map that is dragged to where this Mac is. Only here does a drag move it, so panning the map never does.
/// It takes every other click on the map until "Done".
struct MapLocationMover: View {
    /// Where the pin stands.
    let at: CGPoint
    let me: MyLocation
    /// Whether there is a move to take back.
    let canUndo: Bool
    let drop: (CGPoint) -> Void
    let undo: () -> Void
    let done: () -> Void
    @State private var drag = CGSize.zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.15).contentShape(Rectangle())
            MyPin(me: me).scaleEffect(1.2).position(x: at.x + drag.width, y: at.y + drag.height)
                .gesture(
                    DragGesture()
                        .onChanged { drag = $0.translation }
                        .onEnded { value in
                            drag = .zero
                            drop(CGPoint(x: at.x + value.translation.width, y: at.y + value.translation.height))
                        })
        }
        .overlay(alignment: .top) {
            HStack(spacing: 10) {
                Text("Drag the pin to where this Mac is.").font(.callout.weight(.medium))
                Button("Undo", action: undo).disabled(!canUndo)
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, Theme.Spacing.pt12).padding(.vertical, Theme.Spacing.pt8)
            .background(.regularMaterial, in: Capsule()).padding(.top, Theme.Spacing.pt10)
        }
        .onExitCommand(perform: done)
    }
}
