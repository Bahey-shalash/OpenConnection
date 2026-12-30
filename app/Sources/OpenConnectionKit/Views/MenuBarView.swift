import AppKit
import SwiftUI

/// The pictures of the menu bar item. Template images, so macOS draws them in the menu bar's own colour on a light and on a dark one. A warning
/// brings its own colour: macOS draws a tinted status item in black.
@MainActor enum MenuBarPicture {
    private struct Shown: Equatable {
        var pose: Octopus.Pose
        var figures: [String]
        var isWarning: Bool
        let scale = NSScreen.main?.backingScaleFactor ?? 2
    }
    private static var last: (shown: Shown, image: NSImage)?

    /// The item is asked for every few seconds, all day, and on a quiet Mac it mostly shows the same: then the last picture is used again.
    static func image(_ pose: Octopus.Pose, figures: [String] = [], isWarning: Bool = false) -> NSImage {
        let shown = Shown(pose: pose, figures: figures, isWarning: isWarning)
        if let last, last.shown == shown { return last.image }
        let renderer = ImageRenderer(content: drawn(shown).frame(height: 22).foregroundStyle(isWarning ? .red : .black))
        renderer.scale = shown.scale
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = !isWarning
        last = (shown, image)
        return image
    }
    /// The figures have room for the longest, so that the item keeps its width and the items beside it stay where they are.
    private static func drawn(_ shown: Shown) -> some View {
        HStack(spacing: 4) {
            if shown.figures.count > 1 {
                VStack(alignment: .trailing, spacing: -1) { ForEach(shown.figures, id: \.self) { Text(verbatim: $0) } }
                    .font(.system(size: Theme.FontSize.pt10, weight: .bold).monospacedDigit()).frame(width: 74, alignment: .trailing)
            }
            OctopusShape(pose: shown.pose).frame(width: Octopus.size, height: Octopus.size)
            if shown.figures.count == 1 {
                Text(verbatim: shown.figures[0]).font(.system(size: Theme.FontSize.pt10).monospacedDigit()).frame(width: 62, alignment: .leading)
            }
        }
    }
}

/// The traffic speed in the menu bar.
enum MenuBarRates {
    /// Bytes per second in the newest complete bucket of the five-minute series (the last one is still filling while `now`
    /// is inside it).
    static func current(_ points: [ChartPoint], now: Date) -> (sent: UInt64, received: UInt64) {
        guard let last = points.last else { return (0, 0) }
        let step = points.count > 1 ? max(1, last.date.timeIntervalSince(points[points.count - 2].date)) : 10
        let bucket = points.count > 1 && now.timeIntervalSince(last.date) < step ? points[points.count - 2] : last
        return (UInt64(Double(bucket.sent) / step), UInt64(Double(bucket.received) / step))
    }
}
