import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The monitor's first open, its middle column and its composed actions, moved out of the view.
extension MonitorScreenModelTests {
    private func makeWindowModel() -> MonitorScreenModel {
        let model = MonitorScreenModel()
        var prefs = AppSettings.Monitor()
        model.feed.readPreferences = { prefs }
        model.writePreferences = { prefs = $0 }
        return model
    }

    @Test("the first open of a run goes back to the log or map shown last, and later opens leave the choice alone")
    func firstOpenOfARunGoesBackToWhatWasShownLast() {
        let fresh = makeWindowModel()
        fresh.prepareForOpen(switches: DevelopmentSwitches([:]))
        #expect(fresh.centre == .map, "the map, for somebody who never chose")
        let model = makeWindowModel()
        model.showLog = true
        model.prepareForOpen(switches: DevelopmentSwitches([:]))
        #expect(model.centre == .log)
        model.setMapShown(true)
        model.prepareForOpen(switches: DevelopmentSwitches([:]))
        #expect(model.centre == .map)
        model.setLogShown(true)
        model.prepareForOpen(switches: DevelopmentSwitches([:]))
        #expect(model.centre == .log, "after the first open the toolbar decides")
    }

    @Test("the launch environment can ask for the map on every open")
    func launchEnvironmentCanAskForTheMapOnEveryOpen() {
        let model = makeWindowModel()
        model.prepareForOpen(switches: DevelopmentSwitches([:]))
        model.setLogShown(true)
        model.prepareForOpen(switches: DevelopmentSwitches(["OPENCONNECTION_SHOW_MAP": "1"]))
        #expect(model.centre == .map)
        model.setLogShown(true)
        model.prepareForOpen(switches: DevelopmentSwitches(["OPENCONNECTION_SHOW_MAP": "0"]))
        #expect(model.centre == .log)
    }

    @Test("the map and the log replace each other")
    func mapAndLogReplaceEachOther() {
        let model = makeWindowModel()
        model.showLog = false
        #expect(model.centre == .none)
        model.setMapShown(true)
        #expect(model.centre == .map)
        model.setLogShown(true)
        #expect(model.centre == .log)
        #expect(!model.geo.visible)
        model.setMapShown(true)
        #expect(!model.showLog)
        model.setMapShown(false)
        #expect(model.centre == .none)
        model.setLogShown(true)
        model.setLogShown(false)
        #expect(model.centre == .none)
    }

    @Test("a filter button turns its filter on and back to all")
    func filterButtonTurnsItsFilterOnAndBackToAll() {
        let model = makeWindowModel()
        model.toggleFilter(.denied)
        #expect(model.filter == .denied)
        model.toggleFilter(.incoming)
        #expect(model.filter == .incoming)
        model.toggleFilter(.incoming)
        #expect(model.filter == .all)
    }
}
