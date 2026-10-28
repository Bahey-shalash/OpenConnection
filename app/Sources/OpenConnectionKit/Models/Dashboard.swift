import Foundation

public enum WidgetKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case trafficVolume, sent, received, trafficRate, denied, blocked, dnsLookups, dnsEncryption
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .trafficVolume: String(localized: "Traffic Volume / 24h")
        case .sent: String(localized: "Sent / 24h")
        case .received: String(localized: "Received / 24h")
        case .trafficRate: String(localized: "Traffic Rate")
        case .denied: String(localized: "Denied / 24h")
        case .blocked: String(localized: "Blocked / 24h")
        case .dnsLookups: String(localized: "DNS Lookups")
        case .dnsEncryption: String(localized: "DNS Encryption")
        }
    }
    public var details: String {
        switch self {
        case .trafficVolume: String(localized: "Sent and received traffic in the last 24 hours")
        case .sent: String(localized: "Sent traffic in the last 24 hours")
        case .received: String(localized: "Received traffic in the last 24 hours")
        case .trafficRate: String(localized: "Current upload and download rates")
        case .denied: String(localized: "Connections denied by rules or blocklists in the last 24 hours")
        case .blocked: String(localized: "Connections denied by blocklists in the last 24 hours")
        case .dnsLookups: String(localized: "Encrypted DNS lookups in the DNS proxy's latest report")
        case .dnsEncryption: String(localized: "Whether DNS lookups are encrypted")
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
