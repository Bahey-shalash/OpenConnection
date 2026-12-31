import Foundation
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
import PolicyWire
import Testing

/// A provider-role service whose answers the test scripts, so the bridge sees replies the real service never sends.
final class ScriptedProviderService: NSObject, NSXPCListenerDelegate, ProviderRPC, @unchecked Sendable {
    enum Answer {
        case reply(Data?, String?)
        case silent
    }
    private let lock = NSLock()
    private let listener = NSXPCListener.anonymous()
    private var _ready: Bool?
    private var _evaluate: Answer = .silent
    private var _report: Bool?
    private var _retired: [String] = []
    private var _reports: [Data] = []
    private var _held: [@Sendable (Data?, String?) -> Void] = []
    private var _observations: [Data] = []
    private var _settings: Answer = .reply(nil, "not scripted")
    private var _availability: Answer = .reply(nil, "not scripted")
    private var _availabilityReports: [Data] = []
    private var _connections = 0
    /// - Parameter ready: the answer to the handshake; nil never answers.
    init(ready: Bool? = true) {
        _ready = ready
        super.init()
        listener.delegate = self
        listener.activate()
    }
    deinit { listener.invalidate() }
    var endpoint: NSXPCListenerEndpoint { listener.endpoint }
    var connectionCount: Int { lock.withLock { _connections } }
    var evaluate: Answer {
        get { lock.withLock { _evaluate } }
        set { lock.withLock { _evaluate = newValue } }
    }
    /// The answer to `poll`.
    private var _poll = Answer.reply(nil, "not scripted")
    private var _polls = 0
    var poll: Answer {
        get { lock.withLock { _poll } }
        set { lock.withLock { _poll = newValue } }
    }
    /// How often the bridge asked for a decision.
    var pollCount: Int { lock.withLock { _polls } }
    /// The answer to a report; nil never answers.
    var reportAck: Bool? {
        get { lock.withLock { _report } }
        set { lock.withLock { _report = newValue } }
    }
    /// The answer to `activeDNSProfile`.
    private var _profile = Answer.reply(nil, "not scripted")
    var profile: Answer {
        get { lock.withLock { _profile } }
        set { lock.withLock { _profile = newValue } }
    }
    /// The answer to `dnsProxySettings`.
    var settings: Answer {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }
    /// The answer to `filterAvailability`.
    var availability: Answer {
        get { lock.withLock { _availability } }
        set { lock.withLock { _availability = newValue } }
    }
    /// The open `flowsToEnd` call, which the test answers.
    private var _ending: (@Sendable (Data?, String?) -> Void)?
    /// Answers the open `flowsToEnd` call once there is one.
    func end(_ flowIDs: [UUID]) async throws {
        let data = try JSONEncoder().encode(["flowIDs": flowIDs])
        await until("the bridge asks for flows to end") { self.lock.withLock { self._ending != nil } }
        let reply = lock.withLock { () -> (@Sendable (Data?, String?) -> Void)? in
            defer { _ending = nil }
            return _ending
        }
        reply?(data, nil)
    }
    /// The bridge has a `flowsToEnd` call open.
    var isAskedForFlowsToEnd: Bool { lock.withLock { _ending != nil } }
    /// The `filterAvailability` payloads received, oldest first.
    var availabilityReports: [Data] { lock.withLock { _availabilityReports } }
    var observations: [Data] { lock.withLock { _observations } }
    /// False: `observeDNS` is never answered.
    private var _takesNames = true
    var takesNames: Bool {
        get { lock.withLock { _takesNames } }
        set { lock.withLock { _takesNames = newValue } }
    }
    /// How many requests the service holds unanswered (a `.silent` answer).
    var heldCount: Int { lock.withLock { _held.count } }
    /// Answers every request held so far.
    func releaseHeld(_ data: Data?, _ error: String?) {
        let held = lock.withLock { () -> [@Sendable (Data?, String?) -> Void] in
            defer { _held = [] }
            return _held
        }
        for reply in held { reply(data, error) }
    }
    var retired: [String] { lock.withLock { _retired } }
    var reports: [Data] { lock.withLock { _reports } }
    func invalidate() { listener.invalidate() }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        lock.withLock { _connections += 1 }
        connection.exportedInterface = NSXPCInterface(with: ProviderRPC.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    /// Encodes a service answer for `evaluate` and `poll`.
    static func evaluation(state: String, flowID: UUID? = nil, action: String? = nil) throws -> Data {
        var object: [String: Any] = ["state": state]
        if let flowID, let action {
            object["decision"] = ["flowID": flowID.uuidString, "action": action, "reason": "scripted", "hideFromMonitor": false]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    func ready(withReply reply: @escaping @Sendable (Bool) -> Void) {
        if let answer = lock.withLock({ _ready }) { reply(answer) }
    }
    func report(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        let ack = lock.withLock { () -> Bool? in
            _reports.append(payload)
            return _report
        }
        if let ack { reply(ack) }
    }
    func evaluate(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        switch lock.withLock({ _evaluate }) {
        case .reply(let data, let error): reply(data, error)
        case .silent: lock.withLock { _held.append(reply) }
        }
    }
    func poll(flowID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        let answer = lock.withLock { () -> Answer in
            _polls += 1
            return _poll
        }
        switch answer {
        case .reply(let data, let error): reply(data, error)
        case .silent: lock.withLock { _held.append(reply) }
        }
    }
    func retire(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        lock.withLock { _retired.append(flowID) }
        reply(true)
    }
    func observeDNS(payload: Data, withReply reply: @escaping @Sendable (Bool) -> Void) {
        let answers = lock.withLock { () -> Bool in
            _observations.append(payload)
            return _takesNames
        }
        if answers { reply(true) }
    }
    func activeDNSProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        switch lock.withLock({ _profile }) {
        case .reply(let data, let error): reply(data, error)
        case .silent: lock.withLock { _held.append(reply) }
        }
    }
    func nextDNSState(stateID: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(nil, "not scripted") }
    func sendDNSMetrics(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(nil, "not scripted") }
    func sendDNSLogEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(nil, "not scripted") }
    func dnsProxySettings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        switch lock.withLock({ _settings }) {
        case .reply(let data, let error): reply(data, error)
        case .silent: lock.withLock { _held.append(reply) }
        }
    }
    func flowsToEnd(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { lock.withLock { _ending = reply } }
    func dnsBlockDecisions(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(nil, "not scripted") }
    func filterAvailability(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        let answer = lock.withLock { () -> Answer in
            _availabilityReports.append(payload)
            return _availability
        }
        switch answer {
        case .reply(let data, let error): reply(data, error)
        case .silent: lock.withLock { _held.append(reply) }
        }
    }
}
