import PolicyWire

/// Erases what was recorded about connections, in the service and in this app: the traffic history, the list of places (the service's own
/// list and any CSV file an older version of the app left), and the DNS log.
@MainActor struct HistoryEraser {
    let mirror: ConfigurationMirror
    let destinations: DestinationLog
    let dns: DNSDashboardModel
    /// What the Map and the menu bar hold. nil where the app is about to quit anyway.
    var feed: MonitorFeed?

    /// The service's part is asked first. The CSV leftovers go either way: they are this person's files and nothing else keeps them.
    /// Nothing else here is touched when the service refuses or does not answer: `mirror.syncMessage` says why, and the answer is nil.
    func erase() async -> EraseHistoryResult? {
        guard let result = await mirror.eraseHistory() else {
            destinations.removeLeftovers()
            return nil
        }
        forgetHere()
        return result
    }
    /// The app's own part. The service empties its DNS log itself, so an open log window must not keep those rows.
    func forgetHere() {
        destinations.forget()
        destinations.removeLeftovers()
        dns.clear()
        feed?.forget()
    }
}
