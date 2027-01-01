import Foundation
import Observation
import PolicyCore

/// Made-up connections and what the rules in force would do with them. Trying changes nothing: no rule counts as used, no question is asked
/// and no notification is shown.
@MainActor @Observable public final class Simulation {
    public struct Entry: Identifiable, Sendable {
        public let flow: Flow
        public let decision: Decision
        /// No rule decided, and "Allow Apple apps automatically" lets it through.
        public var allowedAsApple = false
        /// The rule or the list that decided, in the words of "Why?"; empty when none did.
        var decidedBy: [String] = []
        /// What decided, for the page.
        public var why: String {
            if allowedAsApple { return tr("Apps from Apple are allowed") }
            guard decision.ruleID != nil else { return tr("The choice for apps without a rule applies") }
            return decidedBy.isEmpty ? tr("One of your rules decided this") : decidedBy.joined(separator: "\n")
        }
        public var id: String { flow.id }
    }
    private struct Answers {
        var entries: [Entry] = []
        var problem: String?
    }
    public let store: RuleStore
    public var flows: [Flow] = []
    /// The program that connects; empty for any app.
    public var processPath = ""
    public var hostname = "example.com"
    public var address = "203.0.113.10"
    public var port = "443"
    /// Why the last rule was not saved or the last connection not tried.
    private var failure: String?
    /// Asked again when the connections, the rules, the mode or the profile change, and only while somebody looks.
    @ObservationIgnored private let answers = Kept<Bool, Answers>()

    /// The signature of a program, which rules made from a question name it by. Tests give their own.
    @ObservationIgnored var readSignature: (String) -> CodeSignatureInfo? = { CodeSignatureInfo.known(path: $0) }
    /// The programs tried that are Apple's own.
    @ObservationIgnored private var applePrograms: Set<String> = []

    /// The made-up connections are this user's, so that rules for one user are tried as they would work.
    private let userID: UInt32

    public init(store: RuleStore, userID: UInt32 = getuid()) {
        self.store = store
        self.userID = userID
    }

    /// What the rules answer now, the newest connection first.
    public var entries: [Entry] { answers.value(ask).entries }
    /// What went wrong, alone: the page says it aloud, and the number of tries never, which would drown the answer.
    public var problem: String? { failure ?? answers.value(ask).problem }
    /// What went wrong, or how many connections were tried.
    public var notice: String {
        if let problem { return problem }
        if flows.isEmpty { return tr("Tried nothing yet. No real connection is ever touched.") }
        return tr("Tried %lld made-up connections. No real connection was touched.", count: flows.count)
    }

    /// Takes an app dropped or chosen: the rules are about the program inside it.
    public func use(app path: String) {
        processPath = RuleDraft.programPath(path)
    }
    /// Takes a site or an address that was dropped.
    public func use(site name: String) {
        if IPAddressSyntax.isValid(name) {
            address = name
            hostname = ""
        } else {
            hostname = name
        }
    }
    /// What is wrong with what is typed, said beside the field.
    public var addressProblem: String? { IPAddressSyntax.isValid(address) ? nil : tr("Enter an IP address, for example 203.0.113.10.") }
    public var portProblem: String? { UInt16(port) == nil ? tr("Port must be 0-65535.") : nil }
    /// One connection goes to one address: tried as a name, a range would match no rule about it.
    public var siteProblem: String? {
        guard SiteEntry.isRange(hostname) else { return nil }
        return tr("%@ is a range of addresses. Enter a single address, for example 203.0.113.10.", hostname.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    public var canSimulate: Bool { siteProblem == nil && addressProblem == nil && portProblem == nil }

    /// The site as a rule about it names it.
    public var site: String? { SiteEntry.host(in: hostname) }
    /// The app a rule can be about; nil for any app.
    public var appName: String? { processPath.isEmpty ? nil : AppName.of(processPath) }

    /// Keeps the answer. A site blocked for every app goes on My Blocklist, where the Blocking page shows it and the lookups are blocked too.
    public func keep(_ action: Action, forEveryApp: Bool) throws {
        guard let site else { throw StoreError.invalid(tr("Enter the name of a site, like example.com.")) }
        failure = nil
        if forEveryApp, action == .deny {
            try store.repository.blockInstead([SiteEntry.toBlock(site)])
            return
        }
        // An address is no name: a rule about the name "192.0.2.5" would never match.
        var rule = Rule(id: UUID().uuidString, action: action, destination: Destination(IPAddressSyntax.isValid(site) ? .ip : .domain, site))
        if !forEveryApp { rule.process = IdentityPattern(path: RuleDraft.programPath(processPath)) }
        _ = try store.add(rule)
    }
    public func failed(_ error: any Error) { failure = errorText(error) }
    public func simulate() {
        failure = siteProblem ?? portProblem
        guard failure == nil, let remotePort = UInt16(port) else { return }
        let program = RuleDraft.programPath(processPath)
        let subject = AppSubject(path: program, signature: program.isEmpty ? nil : readSignature(program)).recognised(
            as: store.repository.seenPrograms[program])
        if subject.isApple { applePrograms.insert(program) }
        var process = subject.process
        process.instanceID = "sim-instance-\(program)"
        let siteAddress = site.flatMap { IPAddressSyntax.isValid($0) ? $0 : nil }
        let names = siteAddress != nil || hostname.isEmpty ? [] : [site ?? hostname]
        var flow = Flow(
            id: UUID().uuidString, process: process, userID: userID, direction: .outgoing, transport: .tcp,
            remoteAddress: siteAddress ?? address, remotePort: remotePort, verifiedHostnames: names,
            profileID: store.activeProfileID, timestamp: store.now)
        flow.loginSessionID = "sim-session"
        flow.bootID = "sim-boot"
        flows.insert(flow, at: 0)
    }

    private func ask() -> Answers {
        // Building the engine for nothing costs a quiet app time and memory.
        guard !flows.isEmpty else { return Answers() }
        do {
            let ranges = store.settings.monitor.additionalLocalRanges
            let policy = try store.configuration.enforcedPolicy(forProfile: store.activeProfileID, localRanges: ranges)
            var engine = try PolicyEngine(policy: policy)
            let allowsApple = store.settings.general.allowApplePrograms
            let names = ConnectionReason.Names(store.repository)
            return Answers(
                entries: flows.map { flow in
                    var decision = engine.evaluate(flow)
                    // As the service does it, which leaves out the tools that run somebody else's script.
                    let isLetThrough =
                        allowsApple && decision.noRuleMatched == true && decision.action != .allow && applePrograms.contains(flow.process.path)
                        && !flow.process.isScriptingTool
                    if isLetThrough { decision.action = .allow }
                    let decider = decision.ruleID.flatMap { engine.explain(ruleID: $0) }
                    var words = decider.map { ConnectionReason.sentences(decision.action, by: $0, names: names) } ?? []
                    if flow.verifiedHostnames?.isEmpty == false, let note = decision.ruleID.flatMap(store.mirror.unheardName) { words.append(note) }
                    return Entry(flow: flow, decision: decision, allowedAsApple: isLetThrough, decidedBy: words)
                })
        } catch { return Answers(problem: errorText(error)) }
    }
}

extension Configuration {
    /// The policy the service enforces for a profile: with the person's own local ranges (`MonitorSettings.additionalLocalRanges`), leaving
    /// out what it cannot read, as the service does.
    func enforcedPolicy(forProfile profileID: String?, localRanges: [String]) throws -> Policy {
        var policy = try policy(forProfile: profileID)
        let extra = localRanges.filter { (try? PolicyEngine(policy: Policy(rules: [], localNetworkAddresses: [$0]))) != nil }
        if !extra.isEmpty { policy.localNetworkAddresses = (policy.localNetworkAddresses ?? []) + extra }
        return policy
    }
}
