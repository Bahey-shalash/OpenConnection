import Foundation
import Testing
@testable import OpenConnectionKit

/// The menu bar item as in the reference: per-second rates from the newest bucket, and level cells on a log scale.
@MainActor struct MenuBarRatesTests {
    @Test("rates are the bytes per second of the newest bucket")
    func ratesAreBytesPerSecondOfTheNewestBucket() {
        let t = Date(timeIntervalSince1970: 0)
        let points = [ChartPoint(date: t, sent: 0, received: 0), ChartPoint(date: t.addingTimeInterval(10), sent: 1_000, received: 50_000)]
        let r = MenuBarRates.current(points, now: t.addingTimeInterval(25))
        #expect(r.sent == 100)
        #expect(r.received == 5_000)
        #expect(MenuBarRates.current(points, now: t.addingTimeInterval(12)).sent == 0, "while the last bucket fills, the one before is shown")
        #expect(MenuBarRates.current([], now: t).sent == 0)
    }

    @Test("levels rise logarithmically and stay in range")
    func levelsRiseLogarithmicallyAndStayInRange() {
        #expect(MenuBarRates.level(0) == 0)
        #expect(MenuBarRates.level(99) == 0)
        #expect(MenuBarRates.level(100) == 1)
        #expect(MenuBarRates.level(10_000_000) == 6)
        #expect(MenuBarRates.level(UInt64.max) == 6)
        #expect(MenuBarRates.level(10_000) < MenuBarRates.level(1_000_000))
    }

    @Test("the picture is drawn again only when it shows something else")
    func pictureIsDrawnAgainOnlyWhenItChanges() {
        let quiet = MenuBarRates.image(sent: 0, received: 0, bits: false)
        #expect(MenuBarRates.image(sent: 0, received: 0, bits: false) === quiet)
        #expect(quiet.isTemplate)
        let busy = MenuBarRates.image(sent: 0, received: 50_000, bits: false)
        #expect(busy !== quiet)
        #expect(MenuBarRates.image(sent: 0, received: 50_000, bits: true) !== busy, "another unit")
    }
}
