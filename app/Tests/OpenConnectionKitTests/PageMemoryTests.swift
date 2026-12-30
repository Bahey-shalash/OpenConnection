import Foundation
import Testing

@testable import OpenConnectionKit

/// The pages' state on its way from one copy of the app to the next.
@MainActor struct PageMemoryTests {
    @Test("every page's state arrives in another app through the note's JSON")
    func everyPagesStateArrives() throws {
        let old = AppGraph.testing()
        old.navigator.leftAt = MainLocation(start: .rules(.profile("home")))
        old.monitor.filter = .denied
        old.monitor.search = "example"
        old.monitor.mapLook = MapLook.allCases.last ?? .map
        old.monitor.range = .day
        old.monitor.page.list.selection = "row"
        old.appsScreen.search = "curl"
        old.appsScreen.selected = "/usr/bin/curl"
        old.destinationsScreen.state.search = "berlin"
        old.destinationsScreen.state.countryFilter = "DE"
        old.destinationsScreen.selection = ["a", "b"]
        old.rulesScreen.search = "mail"
        old.rulesScreen.showsInspector.toggle()
        old.dns.filterText = "apple"
        old.dns.blockedOnly = true
        let memory = try JSONDecoder().decode(PageMemory.self, from: JSONEncoder().encode(old.pages))
        let new = AppGraph.testing()
        #expect(new.pages != memory)
        new.pages = memory
        #expect(new.pages == old.pages)
        #expect(new.monitor.page.list.selection == "row")
        #expect(new.destinationsScreen.selection == ["a", "b"])
    }
}
