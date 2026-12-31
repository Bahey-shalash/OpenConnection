import SwiftUI

extension View {
    /// Keeps the lines of a list as they stand while the pointer is on it (`SteadyLines`): a line that slides away under the hand makes a click
    /// meant for one app count for another.
    func holds<Line>(_ held: Binding<[Line]?>, as lines: [Line]) -> some View {
        // The gaps between the lines count too: the pointer crosses them on its way.
        contentShape(Rectangle()).onHover { held.wrappedValue = $0 ? lines : nil }.onDisappear { held.wrappedValue = nil }
    }
}
