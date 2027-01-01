import PortsTestSupport
import Foundation
import Testing
@testable import OpenConnectionKit

/// What narrows the Map and the way back.
extension MonitorScreenModelTests {
    private func narrowingModel() -> MonitorScreenModel {
        let model = MonitorScreenModel()
        var preferences = AppSettings.Monitor()
        model.feed.readPreferences = { preferences }
        model.writePreferences = { preferences = $0 }
        return model
    }

    @Test("Reset clears every filter and the search, and opens the time range when that still leaves nothing")
    func resetClearsEverything() {
        let model = narrowingModel()
        #expect(model.narrowedBy.isEmpty)
        model.filter = .denied
        model.search = "example"
        model.onlyPrivateRelay = true
        model.includeLocalNetwork = false
        model.range = .fiveMinutes
        #expect(model.narrowedBy.count == 5)
        model.reset()
        #expect(model.narrowedBy.isEmpty)
        #expect(model.filter == .all && model.search.isEmpty && !model.onlyPrivateRelay && model.includeLocalNetwork)
        #expect(model.range == .all, "there is nothing in the last hour")
        #expect(!model.canWiden)
    }

    @Test("the filter for blocked connections is named as its button and every page name it", .shippedCatalogue("de"))
    func theBlockedFilterIsNamedInWords() {
        let model = narrowingModel()
        model.filter = .denied
        #expect(model.narrowedBy == ["Blockiert"])
    }

    @Test("a longer time range than the usual one does not count as narrowing")
    func aLongerRangeIsNotNarrowing() {
        let model = narrowingModel()
        model.range = .week
        #expect(model.narrowedBy.isEmpty)
        #expect(model.canWiden)
    }

    @Test("pressing the log's button twice returns to what was there")
    func theLogButtonTwiceReturns() {
        let model = narrowingModel()
        model.geo.visible = true
        model.setLogShown(true)
        #expect(model.centre == .log)
        model.setLogShown(false)
        #expect(model.centre == .map)
        model.setMapShown(false)
        model.setLogShown(true)
        model.setLogShown(false)
        #expect(model.centre == .none, "there was neither before")
    }
}
