import Foundation

/// Which columns of History fit beside each other. A table that is too wide is cut off at its right edge, and nothing says that more is there.
enum HistoryColumns {
    /// The width each column opens with, the `ideal` of the table in `DestinationsView`.
    static let opening: [String: Double] = [
        "verdict": 18, "app": 86, "site": 108, "location": 72, "connections": 96, "blocked": 56, "data": 148, "firstSeen": 114, "lastSeen": 114,
        "rules": 78
    ]
    /// What the table puts beside each column, and at its two ends.
    private static let gap = 17.0
    private static let ends = 16.0
    /// What goes first when the room is short. The details of a site say all of these.
    private static let dispensable = ["data", "firstSeen", "lastSeen", "connections"]

    static func total(_ widths: [Double]) -> Double { widths.reduce(ends) { $0 + $1 + gap } }

    /// The columns left out of `chosen` in this much room.
    static func leftOut(of chosen: Set<String>, room: Double) -> Set<String> {
        var left: Set<String> = []
        for id in dispensable where chosen.contains(id) {
            if total(chosen.subtracting(left).compactMap { opening[$0] }) <= room { break }
            left.insert(id)
        }
        return left
    }

    /// The width of a place. The table gives all spare room to the names of apps and sites, so this column takes its share by itself.
    static func place(shown: Set<String>, room: Double) -> Double {
        let spare = room - total(shown.compactMap { opening[$0] })
        return min(widestPlace, max(0, spare) / 3 + (opening["location"] ?? 0))
    }
    /// A city and its country.
    static let widestPlace = 180.0

    /// The saved order and choice of columns. The table saves its widths with them and opens with those, also in a smaller window. When the ones
    /// of the `shown` columns do not fit, they are forgotten here, and the columns share the room there is.
    static func fitting<Saved: Codable>(_ saved: Saved, shown: Set<String>, room: Double) -> Saved {
        guard let data = try? JSONEncoder().encode(saved), let tree = try? JSONSerialization.jsonObject(with: data) else { return saved }
        // The table rounds its widths.
        guard total(widths(in: tree, of: shown)) > room + 1, let plain = try? JSONSerialization.data(withJSONObject: withoutWidths(tree)) else {
            return saved
        }
        return (try? JSONDecoder().decode(Saved.self, from: plain)) ?? saved
    }

    // What SwiftUI saves is a list in which the state of a column follows its name.
    private static let widthKey = "currentWidth"
    private static func widths(in tree: Any, of shown: Set<String>) -> [Double] {
        let list = (tree as? [String: Any])?["perColumnState"] as? [[String: Any]] ?? []
        return zip(list, list.dropFirst()).compactMap { name, state in
            let id = ((name["base"] as? [String: Any])?["explicit"] as? [String: Any])?["_0"] as? String
            return id.map(shown.contains) == true ? state[widthKey] as? Double : nil
        }
    }
    private static func withoutWidths(_ tree: Any) -> Any {
        if let list = tree as? [Any] { return list.map(withoutWidths) }
        guard let object = tree as? [String: Any] else { return tree }
        return object.filter { $0.key != widthKey }.mapValues(withoutWidths)
    }
}
