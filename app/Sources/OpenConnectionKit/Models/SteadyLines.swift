import Foundation

/// Lines that keep their places while the pointer is among them, so that a click lands on the line it was aimed at. What a line says is
/// still brought up to date.
enum SteadyLines {
    /// - Parameter held: the lines as they stood when the pointer came, or nil while it is elsewhere.
    static func shown<Line: Identifiable>(_ fresh: [Line], held: [Line]?) -> [Line] {
        guard let held else { return fresh }
        return held.map { line in fresh.first { $0.id == line.id } ?? line }
    }
}

/// How many lines of each kind the menu bar panel shows, so that all of it fits under the menu bar of a small screen too.
struct PanelLines: Equatable {
    let needs, apps, blocked, answers: Int
    init(screenHeight: CGFloat) {
        let isLow = screenHeight < 820
        needs = isLow ? 1 : 2
        apps = isLow ? 3 : 4
        blocked = isLow ? 2 : 3
        answers = isLow ? 2 : 3
    }
}
