import Clocks
import SwiftUI

/// Brings a row of a long table into view and then lets go of it, so that the person can scroll away.
///
/// One request is not enough (macOS 27.3). A table that was just made does not move at all, and later ones stop short by the difference between
/// the real and the standard height of the rows they pass: two rows too early, with the wanted one below the edge. Each further request starts from
/// where the last one ended, and one for a row in view does nothing.
struct RowJump: ViewModifier {
    static let requests = 3
    static let pause: TimeInterval = 0.03

    @Binding var target: String?
    let scroll: ScrollViewProxy
    let clock: any WallClock
    /// The row it is on the way to. `target` is free for the next wish at once.
    @State private var wanted: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: target, initial: true) { _, new in
                guard let new else { return }
                wanted = new
                target = nil
            }
            .task(id: wanted) {
                guard let wanted else { return }
                for request in 0..<Self.requests {
                    if request > 0, (try? await clock.sleep(for: Self.pause)) == nil { return }
                    scroll.scrollTo(wanted)
                }
                self.wanted = nil
            }
    }
}
