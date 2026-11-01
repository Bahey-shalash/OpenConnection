import XCTest
@testable import OpenConnectionKit

/// The chart's zoom and paging, moved out of the monitor view.
final class ChartWindowTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func points(_ count: Int, step: TimeInterval = 60) -> [ChartPoint] {
        (0..<count).map { ChartPoint(date: start.addingTimeInterval(TimeInterval($0) * step), sent: UInt64($0), received: 0) }
    }

    func testAShortSeriesAlwaysShowsWhole() {
        var window = ChartWindow()
        window.zoomIn()
        XCTAssertEqual(window.visible(of: points(6)).count, 6)
        XCTAssertFalse(window.canZoomIn(count: 6))
    }
    func testEachZoomStepHalvesTheWindowDownToTheMinimum() {
        var window = ChartWindow()
        XCTAssertEqual(window.size(of: 48), 48)
        window.zoomIn()
        XCTAssertEqual(window.size(of: 48), 24)
        window.zoomIn()
        XCTAssertEqual(window.size(of: 48), 12)
        XCTAssertTrue(window.canZoomIn(count: 48))
        window.zoomIn()
        XCTAssertEqual(window.size(of: 48), 6)
        XCTAssertFalse(window.canZoomIn(count: 48), "half of the window would be under the minimum")
        window.zoomIn()
        XCTAssertEqual(window.size(of: 48), ChartWindow.minimumPoints)
    }
    func testAZoomedWindowEndsAtTheNewestPointUntilPagedBack() {
        var window = ChartWindow()
        window.zoomIn()
        let all = points(24)
        XCTAssertEqual(window.visible(of: all).map(\.sent), Array(12..<24).map(UInt64.init))
        window.pageEarlier(count: 24)
        XCTAssertEqual(window.visible(of: all).map(\.sent), Array(6..<18).map(UInt64.init), "half a window back")
        window.pageEarlier(count: 24)
        XCTAssertEqual(window.visible(of: all).map(\.sent), Array(0..<12).map(UInt64.init))
        XCTAssertFalse(window.canPageEarlier(count: 24))
        window.pageEarlier(count: 24)
        XCTAssertEqual(window.pageBack, 12, "never past the oldest point")
        window.pageLater(count: 24)
        XCTAssertEqual(window.pageBack, 6)
        window.showNewest()
        XCTAssertTrue(window.isAtNewest)
    }
    func testAPageBackThatTheSeriesNoLongerHasIsCutToWhatItHas() {
        var window = ChartWindow()
        window.zoomIn()
        window.pageEarlier(count: 24)
        XCTAssertEqual(window.pageBack, 6)
        XCTAssertEqual(window.visible(of: points(14)).count, 7)
        XCTAssertEqual(window.visible(of: points(14)).last?.sent, 13 - 6)
    }
    func testZoomingOutKeepsThePageInsideTheLargerWindow() {
        var window = ChartWindow()
        window.zoomIn()
        window.zoomIn()
        for _ in 0..<6 { window.pageEarlier(count: 24) }
        XCTAssertEqual(window.pageBack, 18)
        XCTAssertTrue(window.zoomOut(count: 24))
        XCTAssertEqual(window.zoom, 1)
        XCTAssertEqual(window.pageBack, 12, "a window of 12 in 24 points can go back only 12")
        XCTAssertTrue(window.zoomOut(count: 24))
        XCTAssertEqual(window.pageBack, 0)
        XCTAssertFalse(window.zoomOut(count: 24), "the whole series already shows: the caller moves to the longer range")
    }
    func testZoomOutIsOfferedWhileZoomedOrWhileALongerRangeExists() {
        var window = ChartWindow()
        XCTAssertTrue(window.canZoomOut(longer: .day))
        XCTAssertFalse(window.canZoomOut(longer: nil))
        window.zoomIn()
        XCTAssertTrue(window.canZoomOut(longer: nil))
    }
    func testResetShowsTheWholeRange() {
        var window = ChartWindow()
        XCTAssertTrue(window.isWholeRange)
        window.zoomIn()
        window.pageEarlier(count: 24)
        XCTAssertFalse(window.isWholeRange)
        window.reset()
        XCTAssertTrue(window.isWholeRange)
    }
    func testTheLongerRangeIsTheNextOneAndTheLastHasNone() {
        XCTAssertEqual(MonitorRange.fiveMinutes.longer, .hour)
        XCTAssertEqual(MonitorRange.hour.longer, .day)
        XCTAssertNil(MonitorRange.allCases.last?.longer)
    }
    func testTheStepIsTheSmallestPositiveGap() {
        XCTAssertEqual(ChartWindow.step(points(1)), 60, "one point has no gap")
        let uneven = [start, start.addingTimeInterval(300), start.addingTimeInterval(360), start.addingTimeInterval(360)].map {
            ChartPoint(date: $0, sent: 0, received: 0)
        }
        XCTAssertEqual(ChartWindow.step(uneven), 60)
    }
    func testTheSpanCountsTheLastBucketAndAnEmptyChartNamesTheRange() {
        XCTAssertEqual(ChartWindow.spanText([], range: .hour), MonitorRange.hour.title)
        let text = ChartWindow.spanText(points(60), range: .hour)
        XCTAssertTrue(text.hasPrefix(tr("Last") + " "))
        XCTAssertTrue(text.contains("1"), "\(text): 59 gaps and one bucket are one hour")
    }
}
