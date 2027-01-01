import Clocks
import Foundation
import Observation
import PolicyCore
import PolicyWire

/// Looks a name up the way every program does, so the lookup takes the path being tested: macOS, then the DNS proxy, then the server.
public protocol NameLookup: Sendable {
    /// Whether macOS found an address for `name`.
    func finds(_ name: String) async -> Bool
}
public struct SystemNameLookup: NameLookup {
    public init() {}
    public func finds(_ name: String) async -> Bool {
        await withCheckedContinuation { continuation in
            // `getaddrinfo` blocks until the answer or macOS's own timeout, so it gets a thread of its own.
            Thread.detachNewThread {
                var found: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(name, nil, nil, &found)
                if let found { freeaddrinfo(found) }
                continuation.resume(returning: status == 0)
            }
        }
    }
}

public struct DNSTestResult: Equatable, Sendable {
    public let domain: String
    public let message: String
}

/// The "Run Test" button of the DNS settings. It looks a name up through macOS and reads in the DNS proxy's log which server answered and
/// whether the lookup was encrypted, so it tests what programs get and not a second path of its own.
@MainActor @Observable public final class DNSTestRunner {
    public private(set) var result: DNSTestResult?
    public private(set) var isRunning = false
    /// The proxy's log, once the service is connected.
    var source: () -> (any DNSSource)? = { nil }
    private let store: RuleStore
    private let lookup: any NameLookup
    private let clock: any WallClock
    /// The proxy hears from the service every two seconds, and sends its log as often.
    private static let proxyInterval: TimeInterval = 2
    private static let logWait: TimeInterval = 6

    public init(store: RuleStore, lookup: any NameLookup, clock: any WallClock) {
        self.store = store
        self.lookup = lookup
        self.clock = clock
    }
    /// False while there is no service whose log could say what happened: Settings does not offer "Run Test" then.
    public var canRun: Bool { source() != nil }

    public func run() async {
        guard let source = source(), !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let dns = store.settings.dns
        // A made-up name is in nobody's memory, so a server has to be asked.
        let asked = dns.testDomainIsCustom ? dns.testDomain : "random-\(Int.random(in: 100_000...999_999)).example.com"
        guard let name = Self.name(of: asked) else {
            result = DNSTestResult(domain: asked, message: tr("Enter the name of a site, for example example.com."))
            return
        }
        do {
            result = DNSTestResult(domain: asked, message: try await outcome(of: name, isMadeUp: !dns.testDomainIsCustom, source))
        } catch { result = DNSTestResult(domain: asked, message: tr("DNS activity could not be read: %@", errorText(error))) }
    }

    /// The name that would be looked up for what was typed; nil when it names no site.
    private static func name(of typed: String) -> String? {
        SiteEntry.host(in: typed).flatMap { HostnameNormalizer.aceName($0, trailingDot: .stripOne) }.flatMap { IPAddressSyntax.isValid($0) ? nil : $0 }
    }
    /// Said beside the field while a custom domain is typed.
    static func domainProblem(_ typed: String) -> String? {
        name(of: typed) == nil ? tr("Enter the name of a site, for example example.com.") : nil
    }

    private func outcome(of name: String, isMadeUp: Bool, _ source: any DNSSource) async throws -> String {
        let proxy = try await source.metrics()
        guard proxy.report != nil, !proxy.stale else { return tr("The DNS proxy is not running, so your DNS servers could not be tested.") }
        let before = try await source.log(filter: DNSLogFilter(), limit: 1).lastSequence
        // The request above turns the log on, and the proxy learns that with its next report.
        if !proxy.loggingActive { try await clock.sleep(for: Self.proxyInterval * 1.5) }
        let hasAddress = await lookup.finds(name)
        guard let entry = try await entry(for: name, after: before, source) else {
            return tr("The DNS proxy did not see this lookup. macOS may still know the answer from before. Try a random domain.")
        }
        return Self.describe(entry, isMissing: !hasAddress && !isMadeUp)
    }

    /// The answered lookup of `name`, else the last one. IPv4 and IPv6 are asked for apart, and one of them can fail alone.
    private func entry(for name: String, after sequence: UInt64, _ source: any DNSSource) async throws -> DNSLogEntry? {
        var filter = DNSLogFilter()
        filter.afterSequence = sequence
        filter.nameContains = name
        let deadline = clock.uptime() + Self.logWait
        while true {
            let entries = try await source.log(filter: filter, limit: 100).entries.filter { $0.name.lowercased() == name }
            if let entry = entries.first(where: { $0.outcome == .answered }) ?? entries.last { return entry }
            guard clock.uptime() < deadline else { return nil }
            try await clock.sleep(for: 0.5)
        }
    }

    /// - Parameter isMissing: a server answered, but not with an address, for a name that was not made up.
    static func describe(_ entry: DNSLogEntry, isMissing: Bool) -> String {
        let server = entry.resolver ?? tr("System DNS")
        let transport = entry.dnsProtocol.flatMap { DNSProtocolChoice(rawValue: $0.rawValue) }
        switch entry.outcome {
        case .answered, .truncated:
            var sentences: [String] = []
            if let transport, transport.isEncrypted {
                sentences.append(tr("%@ answered. The lookup was encrypted (%@).", server, transport.title))
            } else {
                sentences.append(tr("%@ answered. The lookup was not encrypted.", server))
            }
            if entry.usedSecondary { sentences.append(tr("The first server failed or was too slow, so the backup server was used.")) }
            if isMissing { sentences.append(tr("It knows no address for this name.")) }
            return sentences.joined(separator: " ")
        case .blocked: return tr("One of your rules or lists blocks this name, so no server was asked.")
        case .timeout: return tr("%@ did not answer in time.", server)
        default: return tr("The lookup through %@ failed. (%@)", server, entry.details.isEmpty ? entry.outcome.title : entry.details)
        }
    }
}
