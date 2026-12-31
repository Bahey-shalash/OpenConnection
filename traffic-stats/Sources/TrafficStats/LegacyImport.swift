import Foundation

/// What an import of the retired store's archive did (history-store-design.md, section 4).
public struct LegacyImportReport: Sendable, Equatable {
    /// Rows this store had already, given the archive's detail and report state (rule 1).
    public var completed = 0
    /// Flows only the archive had, added with their bytes (rule 2).
    public var added = 0
    /// Flows only the archive had that this store refused: older than its rows are kept, or over a limit (rule 2).
    public var refused = 0
    /// Rows hidden because the archive had hidden them (rule 3).
    public var hidden = 0
    public init(completed: Int = 0, added: Int = 0, refused: Int = 0, hidden: Int = 0) {
        self.completed = completed
        self.added = added
        self.refused = refused
        self.hidden = hidden
    }
}

extension TrafficHistory {
    /// Imports the retired store's archive, by the rules of history-store-design.md, section 4:
    /// 1. A flow this store has too (same user and ID) gets the archive's detail, and its report state unless the row holds a newer
    ///    one. No counter is touched: this store counted the same traffic.
    /// 2. A flow only the archive has is added as open, data and close events at the archive's times, so the buckets, the totals, the
    ///    ledger and the row agree. A flow this store knows as hidden is left alone.
    /// 3. Every row whose digest the archive kept as hidden is hidden here, so a hide that reached only one store still holds.
    /// The archive's per-user totals and timelines are not imported: they duplicate the `all` and `hidden` keys. Running it again
    /// changes nothing. In memory only; the caller makes it durable.
    public mutating func importLegacy(_ archive: LegacyConnectionHistoryArchive) -> LegacyImportReport {
        var report = LegacyImportReport()
        for flow in archive.flows {
            if partitions[flow.userID]?.connections[flow.flowID] != nil {
                if partitions[flow.userID]!.complete(flow.flowID, with: flow) { report.completed += 1 }
            } else if let p = partitions[flow.userID], !p.hiddenDigests.isEmpty, p.hiddenDigests[p.digest(flow.flowID)] != nil {
                continue
            } else if add(flow) {
                report.added += 1
            } else {
                report.refused += 1
            }
        }
        for user in users {
            let hidden = partitions[user]!.connections.keys.filter { archive.hiddenDigests.contains(archive.hiddenDigest(flowID: $0, userID: user)) }
            if !hidden.isEmpty { report.hidden += hide(connectionIDs: hidden.sorted(), userID: user) }
        }
        return report
    }

    /// Rule 2: the flow's events at the archive's times. False when the store refused its open.
    private mutating func add(_ flow: LegacyConnectionHistoryArchive.Flow) -> Bool {
        let host = flow.detail.verifiedHostnames.sorted().first ?? flow.remoteAddress
        let open = TrafficEvent.open(
            at: flow.detail.startedAt, connectionID: flow.flowID, codeIdentity: flow.executablePath, host: host, remoteAddress: flow.remoteAddress,
            remotePort: flow.remotePort, ruleID: flow.ruleID, outcome: flow.verdict, userID: flow.userID, detail: flow.detail)
        guard apply(.event(open)) == nil else { return false }
        for slice in flow.traffic {
            apply(.event(.data(at: slice.at, connectionID: flow.flowID, bytesIn: slice.bytesIn, bytesOut: slice.bytesOut, userID: flow.userID)))
        }
        if let latest = flow.latest {
            if latest.closed { apply(.event(.close(at: latest.observedAt, connectionID: flow.flowID, userID: flow.userID))) }
            let state = ReportState(disposition: flow.verdict, sequence: latest.sequence, reportedAt: latest.observedAt)
            apply(.report(connectionID: flow.flowID, state: state, userID: flow.userID))
        }
        return true
    }
}

extension UserTrafficHistory {
    /// Rule 1: the archive's detail, and its report state unless the row has a newer one. Returns whether anything changed.
    mutating func complete(_ id: String, with flow: LegacyConnectionHistoryArchive.Flow) -> Bool {
        guard var row = connections[id] else { return false }
        var changed = false
        if row.detail != flow.detail {
            row.detail = shared.detail(flow.detail)
            changed = true
        }
        if let latest = flow.latest, (row.report?.sequence ?? 0) < latest.sequence {
            row.report = ReportState(disposition: flow.verdict, sequence: latest.sequence, reportedAt: latest.observedAt)
            changed = true
        }
        connections[id] = row
        return changed
    }
}
