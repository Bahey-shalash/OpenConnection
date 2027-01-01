import CoreGraphics

/// Finds a place for the name beside each pin of the map, so that no name covers another name, a pin or My Location. The most important pins
/// choose first. A pin whose name fits on no side goes without one: its tooltip and the list of places still say it.
struct GeoLabelLayout {
    enum Side: Sendable {
        case above, below, trailing, leading
        /// Where Apple prints the name of a city: to the right of it and a little up. Ours covers that one.
        case printed
    }
    /// A pin that would like to show its name.
    struct Pin {
        let id: String, centre: CGPoint, radius: CGFloat, label: CGSize
    }
    /// The space between a pin and its name.
    static let gap: CGFloat = 3
    /// How much higher than its pin Apple prints a name.
    private static let rise: CGFloat = 4

    /// The part of the map that people see. A name never leaves it.
    let bounds: CGRect
    /// What no name may cover, besides the pins themselves: My Location and the hanging pills.
    let taken: [CGRect]
    /// Where a name may go, the best side first. On a picture of the map, whose printed names cannot be asked to give way, that is over the
    /// printed one or nowhere: it stands there and says the same.
    var choices: [Side] = [.above, .below, .trailing, .leading]
    /// The first pin gets its name wherever that lies, because it is the one that somebody just clicked.
    var namesFirstAlways = true

    /// Where the names go, for at most `limit` pins. `pins` come most important first.
    func sides(for pins: [Pin], among others: [CGRect], limit: Int) -> [String: Side] {
        var placed: [String: Side] = [:]
        var names: [CGRect] = []
        for pin in pins {
            guard placed.count < limit else { break }
            let isFree = { (side: Side) in
                let frame = Self.frame(of: pin, side: side)
                guard bounds.contains(frame) else { return false }
                guard !(taken + names).contains(where: frame.intersects) else { return false }
                // Over a printed name it may touch a neighbour, but not hide it.
                return !others.contains {
                    (side == .printed ? frame.contains(CGPoint(x: $0.midX, y: $0.midY)) : $0.intersects(frame)) && !$0.contains(pin.centre)
                }
            }
            guard let side = choices.first(where: isFree) ?? (namesFirstAlways && pin.id == pins.first?.id ? choices.first : nil) else { continue }
            placed[pin.id] = side
            names.append(Self.frame(of: pin, side: side))
        }
        return placed
    }

    /// How far the middle of a name lies from the middle of its pin.
    static func offset(of label: CGSize, radius: CGFloat, side: Side) -> CGSize {
        let across = radius + gap + label.width / 2
        let up = radius + gap + label.height / 2
        return switch side {
        case .above: CGSize(width: 0, height: -up)
        case .below: CGSize(width: 0, height: up)
        case .trailing: CGSize(width: across, height: 0)
        case .leading: CGSize(width: -across, height: 0)
        case .printed: CGSize(width: across, height: -rise)
        }
    }
    static func frame(of pin: Pin, side: Side) -> CGRect {
        let away = offset(of: pin.label, radius: pin.radius, side: side)
        return CGRect(
            x: pin.centre.x + away.width - pin.label.width / 2, y: pin.centre.y + away.height - pin.label.height / 2, width: pin.label.width,
            height: pin.label.height)
    }
}
