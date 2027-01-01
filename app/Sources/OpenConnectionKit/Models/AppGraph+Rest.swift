import Foundation

/// What the graph does while the app has no window, and how it hands over to a fresh copy of the app (`BackgroundRest`).
extension AppGraph {
    func wireRest() {
        navigator.onOpen = { [rest] in rest.wake() }
        store.mirror.showsUsage = { [rest] in rest.hasWindow }
        store.mirror.showsLists = { [rest] in rest.hasWindow }
        rest.onRest = { [weak self] in self?.letGoOfPages() }
        rest.onWindow = { [store, service, destinations] in
            service.pollSoon()
            Task { await destinations.load() }
            Task {
                await store.mirror.loadLists()
                await store.mirror.readUsage()
            }
        }
        rest.isBusy = { [weak self] in self?.hasUnfinishedWork ?? true }
        rest.handOver = { [weak self] note in await self?.prepareHandOver(&note) }
    }

    /// The list of places is read and kept for the app's windows. It is long (26 MB with 20,000 rows), and the menu bar panel shows none of it.
    var needsDestinations: Bool { rest.hasWindow }

    /// Everything fetched or worked out for a page goes. What the person typed and picked stays.
    private func letGoOfPages() {
        destinations.release()
        store.mirror.letGoOfLists()
        monitor.feed.rest()
        monitor.geo.rest()
        dns.rest()
        appsScreen.rest()
        destinationsScreen.rest()
        IconCache.empty()
        CodeSignatureInfo.forgetAll()
        KnownPrograms.shared.forgetAll()
    }

    /// Something that lives only in this process and would be lost or cut short with it.
    var hasUnfinishedWork: Bool {
        let asks = alerts.queue.nextKind != nil || !alerts.queue.pending.isEmpty || alerts.busy || alerts.countdown.isCounting
        // The menu bar panel, or another view that shows live numbers.
        let watched = monitor.feed.watchers > 0
        let sends = store.mirror.isSending || dnsSettings.isApplying || (service.configured && !service.authenticated)
        let installs =
            updates.isBusy || !activation.busy.isEmpty || activation.refreshing || activation.uninstalling
            || activation.states.values.contains { $0 == .requested || $0 == .awaitingUserApproval }
        let restores = backup.busy || backup.page != .chooseFile || backup.loaded != nil || policyFile.busy || policyFile.page != .chooseFile
        // A new copy would start writing files again.
        let erased = activation.eraser?.hasErased == true
        // Made-up connections and half-edited rules are nowhere else.
        let unsaved = rulesScreen.hasDrafts || !simulation.flows.isEmpty || monitor.feed.source != nil
        return asks || watched || sends || installs || restores || erased || unsaved || dnsTest.isRunning
    }

    private func prepareHandOver(_ note: inout RenewalNote) async {
        await store.flushRemote()
        note.connectionsSeenUntil = monitor.feed.connectionsReadAt
        note.blockedShownUpTo = menuBar.shownUpTo
        note.reportedLists = listFailures.reported
        note.networkDecidedLater = network.decidedLater
        note.pages = pages
        note.newRule = rulesScreen.newRuleDraft.kept
        note.newProfile = rulesScreen.newProfileDraft.kept
        note.newGroup = rulesScreen.newGroupDraft.kept
    }

    /// Takes the place of the copy of the app that started this one: waits until it has left, puts the pages back and starts the work,
    /// without a window.
    public func takeOver(switches: DevelopmentSwitches = .current) async {
        guard case .work(let note) = await rest.takeOver() else { return }
        if let note {
            // Seconds, as the service counts them. Nothing can have been seen after now: a later time would keep notifications away.
            connectionsSeenUntil = note.connectionsSeenUntil.map {
                Date(timeIntervalSince1970: min($0, clock.now()).timeIntervalSince1970.rounded(.down))
            }
            // As above: a later time would keep the next blocks out of the menu bar.
            if let shown = note.blockedShownUpTo { menuBar.alreadyShown(upTo: min(shown, clock.now())) }
            listFailures.reported = note.reportedLists
            network.decidedLater = note.networkDecidedLater
            pages = note.pages
            if let draft = note.newRule { rulesScreen.newRuleDraft.keep(draft, isBlank: false) }
            if let form = note.newProfile { rulesScreen.newProfileDraft.keep(form, isBlank: false) }
            if let form = note.newGroup { rulesScreen.newGroupDraft.keep(form, isBlank: false) }
        }
        launch(switches: switches, atLogin: true)
    }
}
