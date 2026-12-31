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
        let image = draw(pose, figures: figures, isWarning: isWarning, scale: shown.scale)
        image.isTemplate = !isWarning
        last = (shown, image)
        return image
    }
    private static let height: CGFloat = 22, gap: CGFloat = 4
    /// The figures have room for the longest, so that the item keeps its width and the items beside it stay where they are.
    private static let pairRoom: CGFloat = 74, singleRoom: CGFloat = 62
    /// From the top to the line the figures stand on: of one alone, and of the upper of two, which is followed `lineStep` below.
    private static let singleBaseline: CGFloat = 14.5, pairBaseline: CGFloat = 8.5, lineStep: CGFloat = 12

    /// The picture at `scale`, drawn by hand: SwiftUI's `ImageRenderer` kept about 3.5 MB for good, for a picture this small. Two figures stand
    /// left of the octopus, flush right; one stands right of it. `MenuBarPictureTests` compares it with what SwiftUI draws.
    static func draw(_ pose: Octopus.Pose, figures: [String], isWarning: Bool, scale: CGFloat) -> NSImage {
        let isPair = figures.count > 1
        let room = isPair ? pairRoom : figures.isEmpty ? 0 : singleRoom
        let width = Octopus.size + (room > 0 ? room + gap : 0)
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage() }
        // In points from the top left.
        context.translateBy(x: 0, y: height * scale)
        context.scaleBy(x: scale, y: -scale)
        context.setShouldSmoothFonts(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setShouldSubpixelQuantizeFonts(true)
        // As coarse as SwiftUI draws curves.
        context.setFlatness(1)
        // SwiftUI's red, the same in a dark menu bar.
        let color = isWarning ? NSColor(cgColor: Color.red.resolve(in: EnvironmentValues()).cgColor) ?? .systemRed : .black

        context.saveGState()
        context.translateBy(x: isPair ? room + gap : 0, y: (height - Octopus.size) / 2)
        context.scaleBy(x: Octopus.size / Octopus.canvas, y: Octopus.size / Octopus.canvas)
        context.addPath(Octopus.path(pose))
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let font = NSFont.monospacedDigitSystemFont(ofSize: Theme.FontSize.pt10, weight: isPair ? .bold : .regular)
        for (line, figure) in figures.enumerated() {
            let text = fitted(figure, into: room, attributes: [.font: font, .foregroundColor: color])
            let x = isPair ? room - (text.size().width * scale).rounded(.up) / scale : Octopus.size + gap
            let y = isPair ? pairBaseline + CGFloat(line) * lineStep : singleBaseline
            // Without a size to fit into, the point is where the line starts on its baseline.
            text.draw(with: NSRect(x: x, y: y, width: 0, height: 0), options: [])
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let drawn = context.makeImage() else { return NSImage() }
        return NSImage(cgImage: drawn, size: NSSize(width: width, height: height))
    }
    /// `text`, cut at its end with "…" where it is longer than its room.
    private static func fitted(_ text: String, into room: CGFloat, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        var line = NSAttributedString(string: text, attributes: attributes)
        var kept = text
        while line.size().width > room, !kept.isEmpty {
            kept.removeLast()
            line = NSAttributedString(string: kept + "…", attributes: attributes)
        }
        return line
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
