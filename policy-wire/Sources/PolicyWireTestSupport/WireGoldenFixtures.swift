import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

/// Fixed values for the wire and store golden files (PolicyWire and PolicyService tests). Whole seconds only, so ISO 8601
/// round-trips them exactly.
public enum WireGoldenFixtures {
    /// 2027-01-15T08:00:00Z, 821_692_800 seconds after 1 January 2001.
    public static let date = Date(timeIntervalSince1970: 1_800_000_000)
    public static let isoDate = "2027-01-15T08:00:00Z"
    public static let referenceSeconds = "821692800"
    public static let later = Date(timeIntervalSince1970: 1_800_000_060)
    public static let token = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    public static let otherToken = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    public static let flowUUID = UUID(uuidString: "00000000-0000-4000-8000-0000000000F1")!
    /// 32 bytes, the size of an audit token.
    public static let auditToken = Data((0..<32).map { UInt8($0) })
    public static let otherAuditToken = Data((0..<32).map { UInt8(255 - $0) })
    public static let cdHash = Data((0..<20).map { UInt8($0 + 1) })

    public static var rule: Rule {
        var rule = Rule(id: "rule-1", action: .deny, priority: 1, destination: Destination(.domain, "tracker.example"))
        rule.groupID = "group-1"
        rule.notes = "Golden rule"
        rule.lifetime = Lifetime(.untilDate, deadline: date)
        return rule
    }
    public static var configuration: Configuration {
        Configuration(
            policy: Policy(rules: [rule], groups: [RuleGroup(id: "group-1", name: "List")], mode: .silentDeny),
            profiles: [Profile(id: "work", name: "Work", mode: .interactive, priority: 2, networks: [NetworkMatch(wifiSSID: "Office")])])
    }
    public static var flow: Flow {
        var flow = Flow(
            id: flowUUID.uuidString, process: ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl", instanceID: "audit-token:AAEC"),
            userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.9", remotePort: 443, timestamp: date)
        flow.loginSessionID = "audit-session:100001"
        flow.bootID = "boot:1800000000.5"
        return flow
    }
    public static var principal: AgentPrincipal { AgentPrincipal(userID: 501, sessionID: "audit-session:100001") }
    public static var decision: ServiceDecision {
        ServiceDecision(flowID: flowUUID.uuidString, action: .deny, ruleID: "rule-1", reason: "Authenticated user response", hideFromMonitor: false)
    }
    public static var prompt: Prompt {
        Prompt(
            token: token, flow: flow, principal: principal, ruleID: nil, hideFromMonitor: false, processEnded: false, identityChange: identityChange,
            ancestry: [ProcessAncestor(pid: 1, path: "/sbin/launchd")])
    }
    public static var identityChange: IdentityChange {
        IdentityChange(
            severity: .modified,
            subjects: [
                IdentitySubject(
                    role: .process, path: "/Applications/Example.app/Contents/MacOS/Example",
                    stored: StoredIdentity(
                        identifier: "com.example.app", teamIdentifier: "TEAM123456", cdHash: cdHash, signatureKind: .developer,
                        requirement: requirement, storedAt: date),
                    current: CurrentIdentity(
                        identifier: "com.example.app", teamIdentifier: "OTHER00000", cdHash: cdHash, signatureKind: .developer,
                        designatedRequirement: nil, validity: .valid),
                    issues: [.requirementNotSatisfied, .teamChanged], acceptable: true)
            ])
    }
    public static let requirement = #"identifier "com.example.app" and anchor apple generic and certificate leaf[subject.OU] = "TEAM123456""#
    public static var codeRequirement: CodeRequirementRecord {
        CodeRequirementRecord(
            key: "/Applications/Example.app/Contents/MacOS/Example", path: "/Applications/Example.app/Contents/MacOS/Example", requirement: requirement,
            identifier: "com.example.app", teamIdentifier: "TEAM123456", cdHash: cdHash, signatureKind: .developer, createdAt: date, updatedAt: later,
            acceptedModifications: 1)
    }
    public static var descriptor: SubscriptionDescriptor {
        SubscriptionDescriptor(
            id: "list-1", url: "https://lists.example/blocklist.txt", kind: .blocklist, groupID: "group-1", updateIntervalSeconds: 86_400,
            disableNewAllowRules: true, active: true)
    }
    public static var subscriptionInfo: SubscriptionInfo {
        SubscriptionInfo(
            descriptor: descriptor, phase: .upToDate, lastSuccess: date, lastError: "HTTP 503", lastAttempt: later, ruleCount: 3, rejectedLineCount: 1,
            nextDue: later, consecutiveFailures: 0, parseCounts: ["ipv4": 2, "publicSuffixes": 2],
            publicSuffixExamples: ["co.uk", "com.au"])
    }
    public static var networkStatus: NetworkStatus {
        NetworkStatus(
            snapshot: NetworkSnapshot(
                satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "192.168.1.1", ssid: "Office", vpnRemoteHostname: nil,
                observedAt: date),
            matchedProfileID: "work", outcome: .switched, switchedAt: later)
    }
    /// Every field a later version added, none of which an older one needs.
    public static var fullNetworkStatus: NetworkStatus {
        NetworkStatus(
            snapshot: NetworkSnapshot(
                satisfied: true, interfaceName: "en0", interfaceKind: .wifi, gateway: "192.168.1.1", routerHardwareAddress: "10:00:00:00:00:01",
                isSettling: true, ssid: "Office", vpnRemoteHostname: "vpn.example", vpns: [VPNConnection(name: "Office VPN", server: "vpn.example")],
                observedAt: date),
            matchedProfileID: "work", outcome: .switched, switchedAt: later)
    }
    public static var totals: TrafficTotals { TrafficTotals(bytesIn: 10, bytesOut: 20, connections: 3, allowed: 2, denied: 1) }
    public static var location: TrafficLocation {
        TrafficLocation(kind: .located, countryCode: "CH", continentCode: "EU", region: "Zurich", city: "Zurich", latitude: 47.375, longitude: 8.5)
    }
    public static var resolverMetrics: DNSResolverMetrics {
        DNSResolverMetrics(
            creationDate: date, endpoint: "https://dns.example/dns-query", dnsProtocol: .https, serverName: "dns.example", completionCount: 4,
            successCount: 3, failureCount: 1, lastCompletionDate: later, lastError: "timeout", consecutiveOutcomeCount: 2, lastOutcomeSucceeded: true,
            averageResponseTime: 0.25, maximumResponseTime: 0.5, transportMetrics: DNSTransportMetrics(httpVersion: "h2", remoteEndpoint: "192.0.2.53:443"))
    }
    public static var metricsReport: DNSMetricsReport {
        DNSMetricsReport(
            summaryMetrics: DNSSummaryMetrics(
                creationDate: date, queryCount: 5, answeredCount: 4, failureCount: 1, averageResponseTime: 0.125, baseRouteCount: 5,
                queriesByProtocol: ["https": 5], lastCompletionDate: later, blockedCount: 1),
            primaryResolverMetrics: resolverMetrics)
    }
    public static var logEntry: DNSLogEntry {
        DNSLogEntry(
            sequence: 7, time: date, name: "example.com", queryType: "A", outcome: .answered, resolverRole: .primary, resolver: "dns.example",
            dnsProtocol: .https, channel: .udp, route: .base, responseCode: 0, answerSummary: "93.184.216.34", message: nil, latencyMilliseconds: 12.5,
            usedSecondary: false, process: "/usr/bin/curl", userID: 501, ruleID: nil, groupID: nil)
    }
    public static var metricsSnapshot: DNSMetricsSnapshot { DNSMetricsSnapshot(report: metricsReport, receivedAt: later, stale: false, loggingActive: true) }
}
