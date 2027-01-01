@testable import OpenConnectionKit
import Foundation
import Testing

/// The chart's zoom and paging, moved out of the monitor view.
struct ChartWindowTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func points(_ count: Int, step: TimeInterval = 60) -> [ChartPoint] {
        (0..<count).map { ChartPoint(date: start.addingTimeInterval(TimeInterval($0) * step), sent: UInt64($0), received: 0) }
    }

    @Test("a short series always shows whole")
    func shortSeriesAlwaysShowsWhole() {
        var window = ChartWindow()
        window.zoomIn()
        #expect(window.visible(of: points(6)).count == 6)
        #expect(!window.canZoomIn(count: 6))
    }

    @Test("each zoom step halves the window down to the minimum")
    func eachZoomStepHalvesTheWindowDownToTheMinimum() {
        var window = ChartWindow()
        #expect(window.size(of: 48) == 48)
        window.zoomIn()
        #expect(window.size(of: 48) == 24)
        window.zoomIn()
        #expect(window.size(of: 48) == 12)
        #expect(window.canZoomIn(count: 48))
        window.zoomIn()
        #expect(window.size(of: 48) == 6)
        #expect(!window.canZoomIn(count: 48), "half of the window would be under the minimum")
        window.zoomIn()
        #expect(window.size(of: 48) == ChartWindow.minimumPoints)
    }

    @Test("a zoomed window ends at the newest point until paged back")
    func zoomedWindowEndsAtTheNewestPointUntilPagedBack() {
        var window = ChartWindow()
        window.zoomIn()
        let all = points(24)
        #expect(window.visible(of: all).map(\.sent) == Array(12..<24).map(UInt64.init))
        window.pageEarlier(count: 24)
        #expect(window.visible(of: all).map(\.sent) == Array(6..<18).map(UInt64.init), "half a window back")
        window.pageEarlier(count: 24)
        #expect(window.visible(of: all).map(\.sent) == Array(0..<12).map(UInt64.init))
        #expect(!window.canPageEarlier(count: 24))
        window.pageEarlier(count: 24)
        #expect(window.pageBack == 12, "never past the oldest point")
        window.pageLater(count: 24)
        #expect(window.pageBack == 6)
        window.showNewest()
        #expect(window.isAtNewest)
    }

    @Test("a page back the series no longer has is cut to what it has")
    func pageBackThatTheSeriesNoLongerHasIsCutToWhatItHas() {
        var window = ChartWindow()
        window.zoomIn()
        window.pageEarlier(count: 24)
        #expect(window.pageBack == 6)
        #expect(window.visible(of: points(14)).count == 7)
        #expect(window.visible(of: points(14)).last?.sent == 13 - 6)
    }

    @Test("zooming out keeps the page inside the larger window")
    func zoomingOutKeepsThePageInsideTheLargerWindow() {
        var window = ChartWindow()
        window.zoomIn()
        window.zoomIn()
        for _ in 0..<6 { window.pageEarlier(count: 24) }
        #expect(window.pageBack == 18)
        window.zoomOut(count: 24)
        #expect(window.zoom == 1)
        #expect(window.pageBack == 12, "a window of 12 in 24 points can go back only 12")
        window.zoomOut(count: 24)
        #expect(window.pageBack == 0)
    }

    @Test("Zoom Out only takes back zoom steps and never asks for a longer time range")
    func zoomOutOnlyTakesBackZoomSteps() {
        var window = ChartWindow()
        #expect(!window.canZoomOut)
        window.zoomIn()
        #expect(window.canZoomOut)
        window.zoomOut(count: 24)
        window.zoomOut(count: 24)
        #expect(window.isWholeRange && !window.canZoomOut)
    }

    @Test("reset shows the whole range")
    func resetShowsTheWholeRange() {
        var window = ChartWindow()
        #expect(window.isWholeRange)
        window.zoomIn()
        window.pageEarlier(count: 24)
        #expect(!window.isWholeRange)
        window.reset()
        #expect(window.isWholeRange)
    }

    @Test("the step is the smallest positive gap")
    func stepIsTheSmallestPositiveGap() {
        #expect(ChartWindow.step(points(1)) == 60, "one point has no gap")
        let uneven = [start, start.addingTimeInterval(300), start.addingTimeInterval(360), start.addingTimeInterval(360)].map {
            ChartPoint(date: $0, sent: 0, received: 0)
        }
        #expect(ChartWindow.step(uneven) == 60)
    }

    @Test("the span counts the last bucket and an empty chart names the range")
    func spanCountsTheLastBucketAndAnEmptyChartNamesTheRange() {
        #expect(ChartWindow.spanText([], range: .hour) == MonitorRange.hour.title)
        #expect(ChartWindow.spanText(points(60), range: .hour) == MonitorRange.hour.title, "59 gaps and one bucket are one hour")
        let text = ChartWindow.spanText(points(17), range: .hour)
        #expect(text.hasPrefix(tr("Last") + " "))
        #expect(text.contains("17"), "\(text): 16 gaps and one bucket")
    }

    /// The bars start at whole steps, so the time range begins inside the first one: an hour has 61 bars of a minute.
    @Test("the whole chart is called what the time range is called", arguments: MonitorRange.allCases)
    func theWholeChartHasTheNameOfItsRange(range: MonitorRange) {
        let query = MonitorAggregator.seriesQuery(range: range, now: start.addingTimeInterval(1_000_000_037))
        let first = query.from / query.step * query.step
        let bars = stride(from: first, through: query.to, by: Int64.Stride(query.step)).map {
            ChartPoint(date: Date(timeIntervalSince1970: TimeInterval($0)), sent: 1, received: 1)
        }
        #expect(ChartWindow.spanText(bars, range: range) == range.title)
        var window = ChartWindow()
        window.zoomIn()
        let half = ChartWindow.spanText(window.visible(of: bars), range: range)
        #expect(half.hasPrefix(tr("Last") + " ") && half != range.title)
    }

    @Test("paged back, the label gives the dates of the bars and does not call them the last ones")
    func pagedBackItNamesTheDates() {
        let shown = points(60)
        let text = ChartWindow.spanText(shown, range: .hour, atNewest: false)
        #expect(!text.hasPrefix(tr("Last") + " "))
        #expect(text == (shown[0].date..<shown[59].date.addingTimeInterval(60)).formatted(date: .abbreviated, time: .shortened))
    }

    @Test("the bar at a moment is the last one that began by then, and there is none outside of the series")
    func barAtAMoment() {
        let series = points(3)
        #expect(ChartWindow.point(at: series[1].date.addingTimeInterval(1), in: series) == series[1])
        #expect(ChartWindow.point(at: series[2].date, in: series) == series[2])
        #expect(ChartWindow.point(at: series[0].date.addingTimeInterval(-1), in: series) == nil)
        #expect(ChartWindow.point(at: series[2].date.addingTimeInterval(ChartWindow.step(series) + 1), in: series) == nil)
        #expect(ChartWindow.point(at: start, in: []) == nil)
    }
}
