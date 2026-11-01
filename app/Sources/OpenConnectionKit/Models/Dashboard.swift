import Foundation

public enum WidgetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case trafficVolume, sent, received, trafficRate, denied, blocked, dnsLookups, dnsEncryption
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .trafficVolume: tr("Traffic Volume / 24h")
        case .sent: tr("Sent / 24h")
        case .received: tr("Received / 24h")
        case .trafficRate: tr("Traffic Rate")
        case .denied: tr("Denied / 24h")
        case .blocked: tr("Blocked / 24h")
        case .dnsLookups: tr("DNS Lookups")
        case .dnsEncryption: tr("DNS Encryption")
        }
    }
    public var details: String {
        switch self {
        case .trafficVolume: tr("Sent and received traffic in the last 24 hours")
        case .sent: tr("Sent traffic in the last 24 hours")
        case .received: tr("Received traffic in the last 24 hours")
        case .trafficRate: tr("Current upload and download rates")
        case .denied: tr("Connections denied by rules or blocklists in the last 24 hours")
        case .blocked: tr("Connections denied by blocklists in the last 24 hours")
        case .dnsLookups: tr("Encrypted DNS lookups in the DNS proxy's latest report")
        case .dnsEncryption: tr("Whether DNS lookups are encrypted")
        }
    }
    public var symbol: String {
        switch self {
        case .trafficVolume: "arrow.up.arrow.down"
        case .sent: "arrow.up"
        case .received: "arrow.down"
        case .trafficRate: "gauge.with.dots.needle.33percent"
        case .denied: "hand.raised"
        case .blocked: "shield.slash"
        case .dnsLookups: "magnifyingglass"
        case .dnsEncryption: "lock.shield"
        }
    }
}
public enum WidgetSize: String, Codable, Sendable {
    case small, large
    public var units: Int { self == .small ? 1 : 2 }
}

public struct DashboardWidget: Codable, Equatable, Identifiable, Sendable {
    public var kind: WidgetKind
    public var size: WidgetSize
    public var id: String { kind.rawValue }
    public init(_ kind: WidgetKind, _ size: WidgetSize = .small) {
        self.kind = kind
        self.size = size
    }
    public static let defaultArrangement: [DashboardWidget] = [
        .init(.trafficVolume, .large), .init(.denied), .init(.blocked), .init(.trafficRate), .init(.dnsEncryption)
    ]
}

/// Widget placement. Two columns; a small tile takes one cell, a large tile a whole row; four cells per page.
public enum DashboardLayout {
    public static let cellsPerPage = 4
    public static func pages(_ widgets: [DashboardWidget]) -> [[DashboardWidget]] {
        var pages: [[DashboardWidget]] = [[]]
        var used = 0
        for w in widgets {
            let need = w.size == .large ? 2 : 1
            // A large tile starts on a fresh row, so skip the odd cell.
            if w.size == .large, used % 2 == 1 { used += 1 }
            if used + need > cellsPerPage {
                pages.append([])
                used = 0
            }
            pages[pages.count - 1].append(w)
            used += need
        }
        return pages.last?.isEmpty == true && pages.count > 1 ? Array(pages.dropLast()) : pages
    }
    /// The kinds of widget that are not on the Control Center yet, in the order of `WidgetKind.allCases`: what Add Widget offers.
    public static func missing(from widgets: [DashboardWidget]) -> [WidgetKind] {
        WidgetKind.allCases.filter { kind in !widgets.contains { $0.kind == kind } }
    }
    /// One page as rows of two columns: a large tile fills a whole row, small tiles pair up (a small tile left over stands alone).
    public static func rows(_ items: [DashboardWidget]) -> [[DashboardWidget]] {
        var rows: [[DashboardWidget]] = []
        var open: [DashboardWidget] = []
        for w in items {
            if w.size == .large {
                if !open.isEmpty {
                    rows.append(open)
                    open = []
                }
                rows.append([w])
            } else {
                open.append(w)
                if open.count == 2 {
                    rows.append(open)
                    open = []
                }
            }
        }
        if !open.isEmpty { rows.append(open) }
        return rows
    }
    public static func add(_ kind: WidgetKind, to widgets: [DashboardWidget]) -> [DashboardWidget] {
        widgets.contains { $0.kind == kind } ? widgets : widgets + [DashboardWidget(kind)]
    }
    public static func remove(_ kind: WidgetKind, from widgets: [DashboardWidget]) -> [DashboardWidget] { widgets.filter { $0.kind != kind } }
    public static func resize(_ kind: WidgetKind, to size: WidgetSize, in widgets: [DashboardWidget]) -> [DashboardWidget] {
        widgets.map { $0.kind == kind ? DashboardWidget(kind, size) : $0 }
    }
    public static func move(_ kind: WidgetKind, by offset: Int, in widgets: [DashboardWidget]) -> [DashboardWidget] {
        guard let i = widgets.firstIndex(where: { $0.kind == kind }) else { return widgets }
        let j = min(max(i + offset, 0), widgets.count - 1)
        var copy = widgets
        copy.insert(copy.remove(at: i), at: j)
        return copy
    }
}

/// 24-hour numbers behind the widgets.
public struct DailySummary: Equatable, Sendable {
    public var sent: UInt64 = 0
    public var received: UInt64 = 0
    public var denied: Int = 0
    public var blocked: Int = 0
    public init() {}
}
