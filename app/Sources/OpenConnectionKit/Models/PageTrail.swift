import Foundation
import Observation

/// Where the person has been in the main window, so that Back and Forward lead there again, each page as it looked then.
///
/// It also gives back what a link changed. "Show Rules" of an app searches Rules for it: left again with that search untouched, Rules shows
/// what the person had there before. Once they change the search it is theirs, and stays.
@MainActor @Observable final class PageTrail {
    /// A page as it was left.
    struct Stop: Equatable {
        var location: MainLocation
        var pages: PageMemory
        /// What a link had changed on it.
        fileprivate var loan: Loan?
    }
    /// What a link changed on a page: how it was before, and how the link left it.
    fileprivate struct Loan: Equatable {
        let section: MainSection
        let pagesBefore: PageMemory
        let scopeBefore: RuleSidebarItem
        let pages: PageMemory
        let scope: RuleSidebarItem
    }
    private(set) var back: [Stop] = []
    private(set) var ahead: [Stop] = []
    /// As many steps as anyone walks back.
    static let limit = 50
    /// How the pages are now, and a way to change them.
    @ObservationIgnored var read: () -> PageMemory = { PageMemory() }
    @ObservationIgnored var put: (PageMemory) -> Void = { _ in }
    @ObservationIgnored private var loan: Loan?
    /// The pages before a link narrowed the one it opens. The link does so before the window hears of it.
    @ObservationIgnored private var untouched: PageMemory?

    /// Lets a link narrow its page, and remembers how the pages were.
    func narrow(_ change: () -> Void) {
        untouched = read()
        change()
    }

    /// Takes the window to a destination and remembers where it was.
    func go(_ destination: MainDestination, in location: inout MainLocation) {
        switch destination {
        case .back:
            guard let stop = back.popLast() else { return }
            ahead.append(Stop(location: location, pages: read(), loan: loan))
            step(to: stop, in: &location)
        case .forward:
            guard let stop = ahead.popLast() else { return }
            back.append(Stop(location: location, pages: read(), loan: loan))
            step(to: stop, in: &location)
        default: move(to: destination, in: &location)
        }
    }

    private func step(to stop: Stop, in location: inout MainLocation) {
        var next = location
        giveBack(leaving: read(), for: &next)
        next.go(.page(stop.location.section))
        switch next.section {
        case .rules: next.ruleScope = stop.location.ruleScope
        case .status: next.statusTab = stop.location.statusTab
        case .apps: next.selectedApp = stop.location.selectedApp
        default: break
        }
        // Only the page it leads to: what the person did on others meanwhile stays.
        put(read().with(next.section, from: stop.pages))
        location = next
        loan = stop.loan
    }

    private func move(to destination: MainDestination, in location: inout MainLocation) {
        let from = Stop(location: location, pages: untouched ?? read(), loan: loan)
        let search = if case .rules(_, let search) = destination { search } else { String?.none }
        let narrows = untouched != nil || search != nil
        untouched = nil
        var next = location
        next.go(destination)
        let isPlain =
            switch destination {
            case .page, .top: true
            default: false
            }
        // How the page is to be given back once the person goes on.
        var pagesBefore = from.pages
        var scopeBefore = location.ruleScope
        if let loan, loan.section == next.section, !isPlain {
            if narrows, from.pages.isNarrowed(like: loan.pages, on: loan.section) { (pagesBefore, scopeBefore) = (loan.pagesBefore, loan.scopeBefore) }
        } else {
            giveBack(leaving: from.pages, for: &next)
        }
        // A list of rules that a link picked, not the person.
        let picksScope = if case .rules(let scope, _) = destination { location.section != .rules && scope != location.ruleScope } else { false }
        if narrows || picksScope {
            var pages = read()
            if let search { pages.rules.search = search }
            loan = Loan(section: next.section, pagesBefore: pagesBefore, scopeBefore: scopeBefore, pages: pages, scope: next.ruleScope)
        }
        location = next
        guard narrows || !next.isSamePlace(as: from.location) else { return }
        back.append(from)
        if back.count > Self.limit { back.removeFirst() }
        ahead = []
    }
    /// Puts a page back that a link changed, if it is still as the link made it.
    private func giveBack(leaving pages: PageMemory, for location: inout MainLocation) {
        guard let loan else { return }
        self.loan = nil
        if pages.isNarrowed(like: loan.pages, on: loan.section) { put(read().with(loan.section, from: loan.pagesBefore)) }
        if loan.section == .rules, location.ruleScope == loan.scope { location.ruleScope = loan.scopeBefore }
    }
}

extension MainLocation {
    /// Whether Back would lead from one to the other without a visible change. The app picked on the Apps page is no place of its own.
    func isSamePlace(as other: MainLocation) -> Bool {
        section == other.section && (section != .rules || ruleScope == other.ruleScope) && (section != .status || statusTab == other.statusTab)
    }
}

extension PageMemory {
    /// These pages, with one of them as it is in `other`.
    func with(_ section: MainSection, from other: PageMemory) -> PageMemory {
        var pages = self
        switch section {
        case .activity: pages.map = other.map
        case .apps: pages.apps = other.apps
        case .destinations: pages.history = other.history
        case .rules: pages.rules = other.rules
        case .dns: pages.dns = other.dns
        case .home, .alerts, .blocklists, .subscriptions, .profiles, .status: break
        }
        return pages
    }
    /// Whether what hides rows of a page is the same in both. What is picked on it does not count.
    func isNarrowed(like other: PageMemory, on section: MainSection) -> Bool {
        switch section {
        case .activity:
            map.filter == other.map.filter && map.search == other.map.search && map.onlyPrivateRelay == other.map.onlyPrivateRelay
                && map.range == other.map.range && map.includeLocalNetwork == other.map.includeLocalNetwork
        case .apps: apps.search == other.apps.search && apps.filter == other.apps.filter
        case .destinations:
            history.search == other.history.search && history.status == other.history.status && history.program == other.history.program
                && history.country == other.history.country && history.time == other.history.time
        case .rules: rules.search == other.rules.search && rules.changes == other.rules.changes && rules.unused == other.rules.unused
        case .dns: dns.search == other.dns.search && dns.errorsOnly == other.dns.errorsOnly && dns.blockedOnly == other.dns.blockedOnly
        case .home, .alerts, .blocklists, .subscriptions, .profiles, .status: true
        }
    }
}
