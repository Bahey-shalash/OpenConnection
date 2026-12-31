import AppKit
import SwiftUI

/// The padlock octopus of the app icon as the menu bar shows it: one solid shape with the face cut out, in the menu bar's own colour. The lock on
/// its head and its eyes say how things stand. The shapes come from `icon-concepts/menu-bar/make.py`, on a canvas of 36 units.
enum Octopus {
    enum Eyes: CaseIterable {
        /// Watching.
        case awake
        /// Crosses: protection is off.
        case crossed
        /// Pinched shut: something was just blocked.
        case squinting
        /// Two flat lines: nothing gets past.
        case flat
        /// One eye open and one shut: connections are checked, but names are not.
        case winking
        /// Smiling: new apps are let through without a question.
        case smiling
        /// Frowning: new apps are blocked without a question.
        case frowning
        /// Wide open, with a dot beside the lock: a question waits.
        case asking
        /// An exclamation mark in place of the eyes: the filter does not work.
        case alarmed
        /// Shut for a moment, between two faces.
        case closed
    }
    struct Pose: Hashable {
        var eyes: Eyes
        var isUnlocked = false
    }

    static let canvas: CGFloat = 36
    /// How large it is in the menu bar.
    static let size: CGFloat = 18

    /// What is seen on the way from one face to another: the eyes shut, the lock clicks open or shut, and the new face looks out.
    static func blink(from old: Pose, to new: Pose) -> [Pose] {
        guard old != new else { return [] }
        let shut = Pose(eyes: .closed, isUnlocked: old.isUnlocked)
        return old.isUnlocked == new.isUnlocked ? [shut] : [shut, Pose(eyes: .closed, isUnlocked: new.isUnlocked)]
    }

    /// The whole shape, with y pointing down.
    static func path(_ pose: Pose) -> CGPath {
        let body = shackle(isUnlocked: pose.isUnlocked).union(head).union(arms)
        guard pose.eyes == .asking else { return body.subtracting(face(pose.eyes)) }
        return body.subtracting(face(.asking)).subtracting(circle(30, 6, 7)).union(circle(30, 6, 4.8))
    }

    // MARK: the parts

    private static func shackle(isUnlocked: Bool) -> CGPath {
        let path = CGMutablePath()
        let top: CGFloat = isUnlocked ? 8.2 : 9.2
        path.move(to: CGPoint(x: 12, y: 14))
        path.addLine(to: CGPoint(x: 12, y: top))
        path.addArc(center: CGPoint(x: 18, y: top), radius: 6, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        path.addLine(to: CGPoint(x: 24, y: isUnlocked ? 8.8 : 14))
        return path.copy(strokingWithWidth: 3.4, lineCap: .butt, lineJoin: .round, miterLimit: 4)
    }
    private static var head: CGPath {
        CGPath(roundedRect: CGRect(x: 4.5, y: 12, width: 27, height: 15.5), cornerWidth: 7, cornerHeight: 7, transform: nil)
    }
    private static var arms: CGPath {
        func arm(_ start: CGPoint, _ one: CGPoint, _ two: CGPoint, _ end: CGPoint, width: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: start)
            path.addCurve(to: end, control1: one, control2: two)
            return stroke(path, width)
        }
        let left = arm(CGPoint(x: 8.5, y: 25), CGPoint(x: 8, y: 29.5), CGPoint(x: 4.6, y: 30.6), CGPoint(x: 2.6, y: 27.8), width: 3.8)
            .union(arm(CGPoint(x: 15.2, y: 26), CGPoint(x: 15.2, y: 31), CGPoint(x: 12.6, y: 33), CGPoint(x: 9.4, y: 32.4), width: 4))
        return left.union(mirrored(left))
    }

    private static func face(_ eyes: Eyes) -> CGPath {
        switch eyes {
        case .awake: return both(openEye)
        case .winking: return openEye.union(mirrored(lines([(9.6, 19.7), (15, 19.7)], width: 2.6)))
        case .crossed: return both(lines([(9.8, 17.2), (14.8, 22.2)], [(14.8, 17.2), (9.8, 22.2)], width: 2.2))
        case .squinting: return both(lines([(9.8, 17), (14.4, 19.7), (9.8, 22.4)], width: 2.2))
        case .flat: return both(lines([(9.6, 19.7), (15, 19.7)], width: 2.6))
        case .smiling: return both(lines([(9.5, 21.2), (12.2, 18.1), (14.9, 21.2)], width: 2.2))
        case .frowning: return both(lines([(9.4, 17.6), (15, 21.2)], width: 2.6))
        case .asking: return both(circle(12.3, 19.7, 3.7))
        case .alarmed: return lines([(18, 15.2), (18, 20.2)], width: 3).union(circle(18, 24, 1.7))
        case .closed: return both(lines([(9.8, 20.4), (14.8, 20.4)], width: 1.6))
        }
    }
    private static var openEye: CGPath {
        let eye = CGMutablePath()
        eye.addArc(center: CGPoint(x: 12.1, y: 17.8), radius: 3.7, startAngle: 0.33, endAngle: .pi + 0.33, clockwise: false)
        eye.closeSubpath()
        return eye
    }
    private static func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), transform: nil)
    }
    private static func lines(_ lines: [(CGFloat, CGFloat)]..., width: CGFloat) -> CGPath {
        lines.map { points in
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            return stroke(path, width)
        }.reduce(CGMutablePath() as CGPath) { $0.union($1) }
    }
    private static func stroke(_ path: CGPath, _ width: CGFloat) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4)
    }
    /// The left half and the same on the right.
    private static func both(_ left: CGPath) -> CGPath { left.union(mirrored(left)) }
    private static func mirrored(_ path: CGPath) -> CGPath {
        var flip = CGAffineTransform(translationX: canvas, y: 0).scaledBy(x: -1, y: 1)
        return path.copy(using: &flip) ?? path
    }
}

/// The octopus in a view, in the foreground colour.
struct OctopusShape: Shape {
    let pose: Octopus.Pose
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / Octopus.canvas
        let place = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale)
            .translatedBy(x: -Octopus.canvas / 2, y: -Octopus.canvas / 2)
        return Path(Octopus.path(pose)).applying(place)
    }
}
