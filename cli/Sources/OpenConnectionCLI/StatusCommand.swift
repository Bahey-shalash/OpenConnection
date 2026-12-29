import Foundation
import PolicyCore
import PolicyWire

/// `status`: whether this Mac is protected right now, for scripts and for when the app's window does not open.
enum StatusCommand {
    static let spec = CommandSpec(
        "status", summary: "Say whether connections and names are checked right now.",
        options: [OptionSpec("j", "json", help: "Output JSON.")],
        notes: [
            "Exit status 0 only while the filter is switched on and connected to the service. A DNS proxy that is not connected is reported, "
                + "but does not change the exit status."
        ])

    struct Report: Codable, Equatable {
        /// The switch is on and the filter is connected.
        var filtering: Bool
        var filterEnabled: Bool
        /// nil: the service does not report connections.
        var filterConnected: Bool?
        var dnsProxyConnected: Bool?
        var blockAllTraffic: Bool
        var mode: OperationMode
        var activeProfile: String?
        /// Connections that passed or were refused without a decision since the service started.
        var withoutDecision: UInt64
        var rulesRevision: UInt64
        var repairs: StorageRepairs?
    }

    static func run(_ args: ParsedArguments, _ ctx: CommandContext) async throws {
        let service = try ctx.service()
        let (report, names) = try await report(from: service)
        ctx.out(args.flag("json") ? try Format.json(report) : lines(report, names: names).joined(separator: "\n"))
        guard report.filtering else { throw CLIError.failure("connections are not checked") }
    }

    private static func report(from service: any ServiceAPI) async throws -> (Report, GroupNames) {
        let snapshot = try await service.configuration(includeBlocklistRules: false)
        let stored = try await service.settings().data
        let settings = stored.isEmpty ? ServiceSettings() : ServiceSettings(json: stored)
        let verification = try await service.filterVerification()
        let enabled = settings.filterEnabled && snapshot.configuration.policy.filterEnabled != false
        let report = Report(
            filtering: enabled && verification.filterConnected == true, filterEnabled: enabled, filterConnected: verification.filterConnected,
            dnsProxyConnected: verification.dnsProxyConnected,
            blockAllTraffic: settings.blockAllTraffic, mode: snapshot.effectiveMode,
            activeProfile: snapshot.configuration.profiles.first { $0.id == snapshot.activeProfileID }?.name,
            withoutDecision: verification.availability?.withoutDecision ?? 0, rulesRevision: snapshot.revision,
            repairs: try await service.revisions().repairs)
        return (report, try GroupNames(settings: stored, groups: snapshot.configuration.policy.groups ?? []))
    }

    private static func lines(_ report: Report, names: GroupNames) -> [String] {
        func connected(_ value: Bool?) -> String { value.map { $0 ? "connected" : "not connected" } ?? "unknown" }
        var lines = [
            "Filter:            \(report.filterEnabled ? "on" : "off"), \(connected(report.filterConnected))",
            "DNS proxy:         \(connected(report.dnsProxyConnected))",
            "Block All:         \(report.blockAllTraffic ? "on" : "off")",
            "No rule matches:   \(report.mode.rawValue)",
            "Profile:           \(report.activeProfile ?? "none")",
            "Without decision:  \(report.withoutDecision)",
            "Rules revision:    \(report.rulesRevision)"
        ]
        if let repairs = report.repairs {
            if repairs.rules { lines.append("Damaged at start:  rules (the version before the last change is in force)") }
            if repairs.settings { lines.append("Damaged at start:  settings (the version before the last change is in force)") }
            for list in repairs.emptiedLists { lines.append("Damaged at start:  blocklist \(names.title(list)) (empty until its next update)") }
        }
        return lines
    }
}
