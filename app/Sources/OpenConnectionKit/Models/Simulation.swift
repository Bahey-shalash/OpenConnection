import Foundation
import Observation
import PolicyCore

/// Made-up connections and what the rules in force would do with them. Trying changes nothing: no rule counts as used, no question is asked
/// and no notification is shown.
@MainActor @Observable public final class Simulation {
    public struct Entry: Identifiable, Sendable {
        public let flow: Flow
        public let decision: Decision
        public var id: String { flow.id }
    }
    private struct Answers {
        var entries: [Entry] = []
        var problem: String?
    }
    public let store: RuleStore
    public var flows: [Flow] = []
    public var processPath = "/Applications/Example.app/Contents/MacOS/Example"
    public var hostname = "example.com"
    public var address = "203.0.113.10"
    public var port = "443"
    public var selectedAction: Action = .deny
    /// Why the last rule was not saved or the last connection not tried.
    private var failure: String?
    /// Asked again when the connections, the rules, the mode or the profile change, and only while somebody looks.
    @ObservationIgnored private let answers = Kept<Bool, Answers>()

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
        processPath = path.hasSuffix(".app") ? Bundle(path: path)?.executablePath ?? path : path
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
    public var canSimulate: Bool { addressProblem == nil && portProblem == nil }

    public func addDomainRule() {
        let value = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        var rule = Rule(id: UUID().uuidString, action: selectedAction, destination: Destination(.domain, value))
        rule.process = IdentityPattern(path: processPath)
        do {
            _ = try store.add(rule)
            failure = nil
        } catch { failure = errorText(error) }
    }
    public func simulate() {
        failure = portProblem
        guard let remotePort = UInt16(port) else { return }
        var flow = Flow(
            id: UUID().uuidString, process: ProcessIdentity(path: processPath, instanceID: "sim-instance-\(processPath)"), userID: userID, direction: .outgoing,
            transport: .tcp, remoteAddress: address, remotePort: remotePort, verifiedHostnames: hostname.isEmpty ? [] : [hostname],
            profileID: store.activeProfileID, timestamp: store.now)
        flow.loginSessionID = "sim-session"
        flow.bootID = "sim-boot"
        flows.insert(flow, at: 0)
    }

    /// The menu bar and the Profiles page still call this after their changes. It is not needed: the answers follow the rules by themselves.
    public func refresh() {}

    private func ask() -> Answers {
        // Building the engine for nothing costs a quiet app time and memory.
        guard !flows.isEmpty else { return Answers() }
        do {
            let policy = try store.configuration.policy(forProfile: store.activeProfileID)
            var engine = try PolicyEngine(policy: policy)
            return Answers(entries: flows.map { Entry(flow: $0, decision: engine.evaluate($0)) })
        } catch { return Answers(problem: errorText(error)) }
    }
}
