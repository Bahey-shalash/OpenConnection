import Foundation

/// Every page as the person left it: where they were, what they typed, picked and filtered by. No fetched data. A renewal hands it to the new
/// copy of the app, so that the window opens on what was closed.
struct PageMemory: Codable, Equatable, Sendable {
    struct Map: Codable, Equatable, Sendable {
        var page = MonitorPageState(), window = MonitorPageState()
        var filter = MonitorFilter.all
        var search = ""
        var onlyPrivateRelay = false
        var look = MapLook.map
        var camera: MapCameraMemory?
        /// Nil in a note from before the range was in it.
        var range: MonitorRange?
        /// Nil in a note from before the switch was in it.
        var includeLocalNetwork: Bool?
    }
    struct Apps: Codable, Equatable, Sendable {
        var search = ""
        var filter = AppsFilter.all
        var sort = AppsSort.recent
        var selected: String?
    }
    struct History: Codable, Equatable, Sendable {
        var search = ""
        var status = DestinationStatusFilter.all
        var program: String?
        var country: String?
        var time = DestinationTimeFilter.all
        var selection: Set<String> = []
        var showsInspector = false
    }
    struct Rules: Codable, Equatable, Sendable {
        var search = ""
        var changes = RecentChangeKind.all
        var unused = UnusedPeriod.month
        var showsInspector = true
    }
    struct DNS: Codable, Equatable, Sendable {
        var tab = 0
        var showsDetails = false
        var search = ""
        var errorsOnly = false
        var blockedOnly = false
    }
    var location: MainLocation?
    var map = Map()
    var apps = Apps()
    var history = History()
    var rules = Rules()
    var dns = DNS()
}

extension MonitorFilter: Codable {}
extension MapLook: Codable {}
extension AppsFilter: Codable {}
extension AppsSort: Codable {}
extension DestinationStatusFilter: Codable {}
extension DestinationTimeFilter: Codable {}
extension RecentChangeKind: Codable {}
extension UnusedPeriod: Codable {}

extension AppGraph {
    /// Reads the pages' state, or puts it back.
    var pages: PageMemory {
        get {
            var memory = PageMemory()
            memory.location = navigator.leftAt
            memory.map = mapMemory
            memory.apps = PageMemory.Apps(search: appsScreen.search, filter: appsScreen.filter, sort: appsScreen.sort, selected: appsScreen.selected)
            let list = destinationsScreen.state
            memory.history = PageMemory.History(
                search: list.search, status: list.statusFilter, program: list.programFilter, country: list.countryFilter, time: list.timeFilter,
                selection: destinationsScreen.selection, showsInspector: destinationsScreen.showsInspector)
            memory.rules = PageMemory.Rules(
                search: rulesScreen.search, changes: rulesScreen.changeKind, unused: rulesScreen.unusedPeriod, showsInspector: rulesScreen.showsInspector)
            memory.dns = PageMemory.DNS(
                tab: dns.tab, showsDetails: dns.showsDetails, search: dns.filterText, errorsOnly: dns.errorsOnly, blockedOnly: dns.blockedOnly)
            return memory
        }
        set {
            navigator.leftAt = newValue.location
            mapMemory = newValue.map
            let apps = newValue.apps
            (appsScreen.search, appsScreen.filter, appsScreen.sort, appsScreen.selected) = (apps.search, apps.filter, apps.sort, apps.selected)
            let list = newValue.history
            var state = destinationsScreen.state
            (state.search, state.statusFilter, state.programFilter) = (list.search, list.status, list.program)
            (state.countryFilter, state.timeFilter) = (list.country, list.time)
            destinationsScreen.state = state
            (destinationsScreen.selection, destinationsScreen.showsInspector) = (list.selection, list.showsInspector)
            let rules = newValue.rules
            (rulesScreen.search, rulesScreen.changeKind, rulesScreen.unusedPeriod, rulesScreen.showsInspector) =
                (rules.search, rules.changes, rules.unused, rules.showsInspector)
            let names = newValue.dns
            (dns.tab, dns.showsDetails, dns.filterText, dns.errorsOnly, dns.blockedOnly) =
                (names.tab, names.showsDetails, names.search, names.errorsOnly, names.blockedOnly)
        }
    }
}

extension AppGraph {
    /// The Map's part of `pages`.
    private var mapMemory: PageMemory.Map {
        get {
            PageMemory.Map(
                page: monitor.page, window: monitor.window, filter: monitor.filter, search: monitor.search, onlyPrivateRelay: monitor.onlyPrivateRelay,
                look: monitor.mapLook, camera: monitor.camera, range: monitor.range, includeLocalNetwork: monitor.includeLocalNetwork)
        }
        set {
            let map = newValue
            (monitor.page, monitor.window, monitor.filter, monitor.search) = (map.page, map.window, map.filter, map.search)
            (monitor.onlyPrivateRelay, monitor.mapLook, monitor.camera) = (map.onlyPrivateRelay, map.look, map.camera)
            if let range = map.range, range != monitor.range { monitor.range = range }
            // Going back to where a link led shows the local network again, and does not turn the switch on by that.
            if let local = map.includeLocalNetwork, local != monitor.includeLocalNetwork {
                if local { monitor.linkShowsLocal = true } else { monitor.includeLocalNetwork = false }
            }
        }
    }
}
