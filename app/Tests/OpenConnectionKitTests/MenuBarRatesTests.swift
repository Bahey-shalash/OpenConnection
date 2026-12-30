import Foundation
import Testing
@testable import OpenConnectionKit

/// The picture of the menu bar item: the octopus and per-second rates from the newest bucket.
@MainActor struct MenuBarRatesTests {
    private let awake = Octopus.Pose(eyes: .awake)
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

    @Test("the picture is drawn again only when it shows something else")
    func pictureIsDrawnAgainOnlyWhenItChanges() {
        let quiet = MenuBarPicture.image(awake, figures: ["↑ 0 B/s", "↓ 0 B/s"])
        #expect(MenuBarPicture.image(awake, figures: ["↑ 0 B/s", "↓ 0 B/s"]) === quiet)
        #expect(quiet.isTemplate)
        #expect(MenuBarPicture.image(awake, figures: ["↑ 0 B/s", "↓ 5 KB/s"]) !== quiet)
        #expect(MenuBarPicture.image(Octopus.Pose(eyes: .asking), figures: ["↑ 0 B/s", "↓ 0 B/s"]) !== quiet, "another face")
        #expect(!MenuBarPicture.image(awake, isWarning: true).isTemplate, "a warning keeps its red")
    }

    @Test("the item keeps its width while the figures and the face change, so that the items beside it stay where they are")
    func theItemKeepsItsWidth() {
        let off = Octopus.Pose(eyes: .crossed, isUnlocked: true)
        #expect(MenuBarPicture.image(awake, figures: ["7 B/s"]).size == MenuBarPicture.image(off, figures: ["123.4 MB/s"]).size)
        #expect(MenuBarPicture.image(awake, figures: ["↑ 7 B/s", "↓ 7 B/s"]).size == MenuBarPicture.image(off, figures: ["↑ 123.4 MB/s", "↓ 1 B/s"]).size)
        #expect(MenuBarPicture.image(awake).size.width == Octopus.size)
    }
}
