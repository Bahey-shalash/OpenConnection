import Foundation

/// The part of the loaded traffic series that is on screen: each zoom step halves it, and it can be paged back from the newest point.
public struct ChartWindow: Codable, Equatable, Sendable {
    /// The fewest points a zoomed window shows.
    public static let minimumPoints = 6
    public private(set) var zoom = 0
    public private(set) var pageBack = 0

    public init() {}

    /// How many points of a series of `count` are on screen.
    public func size(of count: Int) -> Int { Self.size(of: count, zoom: zoom) }
    private static func size(of count: Int, zoom: Int) -> Int { min(count, max(minimumPoints, count >> zoom)) }

    public func visible(of all: [ChartPoint]) -> [ChartPoint] {
        guard all.count > Self.minimumPoints else { return all }
        let size = size(of: all.count)
        let back = min(pageBack, all.count - size)
        return Array(all[(all.count - size - back)..<(all.count - back)])
    }

    /// The bar at a moment: the last one that began by then.
    public static func point(at moment: Date, in points: [ChartPoint]) -> ChartPoint? {
        guard let first = points.first, let last = points.last, moment >= first.date, moment <= last.date.addingTimeInterval(step(points)) else { return nil }
        return points.last { $0.date <= moment }
    }

    public func canZoomIn(count: Int) -> Bool { count > Self.minimumPoints && size(of: count) / 2 >= Self.minimumPoints }
    public var isWholeRange: Bool { zoom == 0 && pageBack == 0 }
    public var isAtNewest: Bool { pageBack == 0 }
    public func canPageEarlier(count: Int) -> Bool { pageBack < maxBack(count) }
    private func maxBack(_ count: Int) -> Int { max(0, count - size(of: count)) }
    /// Zoom Out only takes back zoom steps: how far back the Map looks is the person's choice of time range, which this leaves alone.
    public var canZoomOut: Bool { zoom > 0 }

    public mutating func zoomIn() { zoom += 1 }
    /// One step out, keeping the page inside the larger window.
    public mutating func zoomOut(count: Int) {
        guard zoom > 0 else { return }
        zoom -= 1
        pageBack = min(pageBack, max(0, count - size(of: count)))
    }
    public mutating func pageEarlier(count: Int) { pageBack = min(maxBack(count), pageBack + max(1, size(of: count) / 2)) }
    public mutating func pageLater(count: Int) { pageBack = max(0, pageBack - max(1, size(of: count) / 2)) }
    public mutating func showNewest() { pageBack = 0 }
    public mutating func reset() {
        zoom = 0
        pageBack = 0
    }

    /// The width of one bucket: the smallest gap between neighbouring points.
    public static func step(_ pts: [ChartPoint]) -> TimeInterval {
        let gaps = zip(pts, pts.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.filter { $0 > 0 }
        return gaps.min() ?? 60
    }
    /// "Last 1 hour, 16 minutes": the time the visible bars cover. Paged back they are not the last ones, so their dates stand there. All bars
    /// together are the range: it begins inside the first one, so their widths add up to a little more.
    public static func spanText(_ pts: [ChartPoint], range: MonitorRange, atNewest: Bool = true) -> String {
        guard let first = pts.first, let last = pts.last else { return range.title }
        let step = step(pts)
        if !atNewest { return (first.date..<last.date.addingTimeInterval(step)).formatted(date: .abbreviated, time: .shortened) }
        let span = last.date.timeIntervalSince(first.date) + step
        if span >= range.seconds ?? MonitorAggregator.longestSeries { return range.title }
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.day, .hour, .minute, .second]
        f.maximumUnitCount = 2
        guard let text = f.string(from: span) else { return range.title }
        return tr("Last %@", text)
    }
}
