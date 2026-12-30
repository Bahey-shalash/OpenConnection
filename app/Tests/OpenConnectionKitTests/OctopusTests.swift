import CoreGraphics
import Testing

@testable import OpenConnectionKit

/// The drawing of the octopus: every state looks different without colour, and nothing is cut off.
struct OctopusTests {
    private func pixels(_ pose: Octopus.Pose, side: Int = 36) throws -> [UInt8] {
        let context = try #require(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.scaleBy(x: CGFloat(side) / Octopus.canvas, y: CGFloat(side) / Octopus.canvas)
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(Octopus.path(pose))
        context.fillPath()
        let data = try #require(context.data)
        return Array(UnsafeRawBufferPointer(start: data, count: side * side))
    }

    @Test("every face can be told from every other at the size of the menu bar")
    func everyFaceIsItsOwn() throws {
        let faces = try Octopus.Eyes.allCases.map { try pixels(Octopus.Pose(eyes: $0)) }
        for (i, one) in faces.enumerated() {
            for other in faces[(i + 1)...] { #expect(zip(one, other).count { abs(Int($0) - Int($1)) > 100 } >= 12) }
        }
        #expect(try pixels(Octopus.Pose(eyes: .crossed)) != pixels(Octopus.Pose(eyes: .crossed, isUnlocked: true)))
    }

    @Test("every face stays on its canvas")
    func everyFaceStaysOnItsCanvas() {
        let canvas = CGRect(x: 0, y: 0, width: Octopus.canvas, height: Octopus.canvas)
        for eyes in Octopus.Eyes.allCases {
            for isUnlocked in [false, true] { #expect(canvas.contains(Octopus.path(Octopus.Pose(eyes: eyes, isUnlocked: isUnlocked)).boundingBoxOfPath)) }
        }
    }

    @Test("a blink shuts the eyes before the lock moves, and nothing blinks without a change")
    func aBlinkShutsTheEyesFirst() {
        let on = Octopus.Pose(eyes: .awake)
        let off = Octopus.Pose(eyes: .crossed, isUnlocked: true)
        #expect(Octopus.blink(from: on, to: off) == [Octopus.Pose(eyes: .closed), Octopus.Pose(eyes: .closed, isUnlocked: true)])
        #expect(Octopus.blink(from: on, to: Octopus.Pose(eyes: .asking)) == [Octopus.Pose(eyes: .closed)])
        #expect(Octopus.blink(from: on, to: on).isEmpty)
    }
}
