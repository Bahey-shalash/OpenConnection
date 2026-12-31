import AppKit
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// The menu bar picture is drawn by hand, to spare the memory SwiftUI's `ImageRenderer` keeps. It has to look as SwiftUI drew it.
@MainActor struct MenuBarPictureTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var testDescription: String
        var pose = Octopus.Pose(eyes: .awake)
        var figures: [String] = []
        var isWarning = false
    }
    nonisolated static let cases = [
        Case(testDescription: "the resting face"),
        Case(testDescription: "a warning", pose: Octopus.Pose(eyes: .alarmed, isUnlocked: true), isWarning: true),
        Case(testDescription: "a warning with figures", pose: Octopus.Pose(eyes: .asking), figures: ["↑ 3.4 MB/s", "↓ 999.9 Mb/s"], isWarning: true),
        Case(testDescription: "one figure", figures: ["12.5 KB/s"]),
        Case(testDescription: "two figures", pose: Octopus.Pose(eyes: .crossed, isUnlocked: true), figures: ["↑ 0 B/s", "↓ 999.9 MB/s"]),
        Case(testDescription: "one figure longer than its room", figures: ["1000.0 MB/s"]),
        Case(testDescription: "two figures longer than their room", figures: ["↑ 1000.0 MB/s", "↓ 1000.0 Mb/s"])
    ]
    /// The most any channel of a pixel may differ, of 255: CoreGraphics smooths the edges of the octopus a little differently. The figures match.
    static let tolerance = 24

    @Test("the drawing matches what SwiftUI drew, at both scales of a screen", arguments: cases, [CGFloat(1), 2])
    func theDrawingMatchesWhatSwiftUIDrew(_ c: Case, scale: CGFloat) throws {
        let renderer = ImageRenderer(content: Self.swiftUI(c).frame(height: 22).foregroundStyle(c.isWarning ? .red : .black))
        renderer.scale = scale
        let old = try #require(renderer.nsImage)
        let new = MenuBarPicture.draw(c.pose, figures: c.figures, isWarning: c.isWarning, scale: scale)
        #expect(new.size == old.size)
        let (before, after) = (try Self.pixels(old), try Self.pixels(new))
        #expect(before.width == after.width && before.height == after.height)
        try #require(before.bytes.count == after.bytes.count)
        let worst = zip(before.bytes, after.bytes).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        #expect(worst <= Self.tolerance)
        #expect(before.bytes.contains { $0 > 0 }, "there is something to compare")
    }

    @Test("a warning keeps its own colour, everything else is left to the menu bar")
    func aWarningKeepsItsOwnColour() {
        #expect(MenuBarPicture.image(Octopus.Pose(eyes: .awake)).isTemplate)
        #expect(!MenuBarPicture.image(Octopus.Pose(eyes: .alarmed), isWarning: true).isTemplate)
    }

    /// The layout the picture had while SwiftUI drew it.
    private static func swiftUI(_ c: Case) -> some View {
        HStack(spacing: 4) {
            if c.figures.count > 1 {
                VStack(alignment: .trailing, spacing: -1) { ForEach(c.figures, id: \.self) { Text(verbatim: $0) } }
                    .font(.system(size: Theme.FontSize.pt10, weight: .bold).monospacedDigit()).frame(width: 74, alignment: .trailing)
            }
            OctopusShape(pose: c.pose).frame(width: Octopus.size, height: Octopus.size)
            if c.figures.count == 1 {
                Text(verbatim: c.figures[0]).font(.system(size: Theme.FontSize.pt10).monospacedDigit()).frame(width: 62, alignment: .leading)
            }
        }
    }
    private static func pixels(_ image: NSImage) throws -> (width: Int, height: Int, bytes: [UInt8]) {
        // The representation's own picture: asked for its `cgImage`, the image would scale one for this screen.
        let representation = try #require(image.representations.first)
        let picture = try #require(representation.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let (width, height) = (representation.pixelsWide, representation.pixelsHigh)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return (width, height, bytes)
    }
}
