import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import AgentClient

final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
    func get() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
final class HoldingEndpoint: NSObject, AgentRPC, @unchecked Sendable {
    let received: @Sendable () -> Void
    let promptData: Data?
    /// The answer to `history`; set before the first call.
    var historyData: Data?
    let responseData: Data?
    private let lock = NSLock()
    private var replies: [@Sendable (Data?, String?) -> Void] = []
    init(promptData: Data? = nil, responseData: Data? = nil, received: @escaping @Sendable () -> Void = {}) {
        self.received = received
        self.promptData = promptData
        self.responseData = responseData
    }
    func prompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        if let promptData {
            reply(promptData, nil)
            received()
            return
        }
        lock.lock()
        replies.append(reply)
        lock.unlock()
        received()
    }
    func respond(token: String, action: String, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        if let responseData { reply(responseData, nil) } else { reply(nil, "Unavailable") }
    }
    func history(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { reply(historyData, historyData == nil ? "Unavailable" : nil) }
    func hide(flowID: String, withReply reply: @escaping @Sendable (Bool) -> Void) { reply(false) }
    // Configuration, rule-reply and statistics calls. `configReply` answers all of them with one canned result,
    // or with a stable service error code when `configError` is set. The last payload is kept for assertions.
    var configReply: Data?
    var connection: NSXPCConnection?
    func pushToClient(_ payload: Data) { (connection?.remoteObjectProxy as? AgentChangeReceiver)?.serviceDidChange(payload: payload) }
    func pushDNSToClient(_ payload: Data) { (connection?.remoteObjectProxy as? AgentChangeReceiver)?.dnsDidUpdate?(payload: payload) }
    var configError: String? = "unavailable"
    private let payloadLock = NSLock()
    private var payloads: [String: Data] = [:]
    func lastPayload(_ call: String) -> Data? {
        payloadLock.lock()
        defer { payloadLock.unlock() }
        return payloads[call]
    }
    /// Answers the calls it knows in place of `configReply`; set before the first call.
    var answers: (@Sendable (_ call: String, _ payload: Data?) -> (Data?, String?)?)?
    private func answer(_ call: String, _ payload: Data?, _ reply: @Sendable (Data?, String?) -> Void) {
        payloadLock.lock()
        if let payload { payloads[call] = payload }
        payloadLock.unlock()
        if let own = answers?(call, payload) { return reply(own.0, own.1) }
        if let configReply { reply(configReply, nil) } else { reply(nil, configError) }
    }
    func respondWithRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("respondWithRule", payload, reply) }
    func configurationRevisions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("configurationRevisions", nil, reply) }
    func configuration(includeBlocklistRules: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        answer("configuration", Data([includeBlocklistRules ? 1 : 0]), reply)
    }
    func updateConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateConfiguration", payload, reply) }
    func settings(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("settings", nil, reply) }
    func updateSettings(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateSettings", payload, reply) }
    func trafficTop(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficTop", payload, reply) }
    func trafficSeries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficSeries", payload, reply) }
    func trafficConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficConnections", payload, reply) }
    func trafficOverview(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficOverview", nil, reply) }
    func ruleUsage(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("ruleUsage", nil, reply) }
    func hideConnections(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("hideConnections", payload, reply) }
    func cancelPrompt(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("cancelPrompt", payload, reply) }
    func cancelTerminatedPrompts(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("cancelTerminatedPrompts", nil, reply) }
    func subscriptions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscriptions", nil, reply) }
    func addSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("addSubscription", payload, reply) }
    func removeSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("removeSubscription", payload, reply) }
    func setSubscriptionActive(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setSubscriptionActive", payload, reply) }
    func updateSubscription(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("updateSubscription", payload, reply) }
    func activeProfile(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("activeProfile", nil, reply) }
    func setActiveProfile(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setActiveProfile", payload, reply) }
    func networkStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("networkStatus", nil, reply) }
    func filterVerification(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("filterVerification", nil, reply) }
    func trafficStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficStatus", nil, reply) }
    func subscribeToChanges(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscribeToChanges", nil, reply) }
    func unsubscribeFromChanges(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(configReply != nil) }
    // Identity-change panel, code requirements, re-encryption and log categories.
    func dnsMetrics(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("dnsMetrics", nil, reply) }
    func dnsLog(payload: Data, limit: Int, withReply reply: @escaping @Sendable (Data?, String?) -> Void) {
        answer("dnsLog", payload + Data("|\(limit)".utf8), reply)
    }
    func subscribeToDNS(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscribeToDNS", payload, reply) }
    func unsubscribeFromDNS(withReply reply: @escaping @Sendable (Bool) -> Void) { reply(configReply != nil) }
    func trafficGeoSummary(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficGeoSummary", payload, reply) }
    func trafficDestinations(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficDestinations", payload, reply) }
    func eraseHistory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("eraseHistory", payload, reply) }
    func acceptStatisticsRollback(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("acceptStatisticsRollback", nil, reply) }
    func subscriptionStoreStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("subscriptionStoreStatus", nil, reply) }
    func explain(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("explain", payload, reply) }
    func trafficNewActivity(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("trafficNewActivity", payload, reply) }
    func seenPrograms(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("seenPrograms", payload, reply) }
    func programAccessLog(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("programAccessLog", nil, reply) }
    func setErasesOnRemoval(_ erases: Bool, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setErasesOnRemoval", nil, reply) }
    func setFocus(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setFocus", payload, reply) }
    func focusStatus(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("focusStatus", nil, reply) }
    func takeHeldQuestions(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("takeHeldQuestions", nil, reply) }
    func blocklistEntries(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("blocklistEntries", payload, reply) }
    func proposeRule(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("proposeRule", payload, reply) }
    func codeRequirements(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("codeRequirements", nil, reply) }
    func resolveIdentityChange(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("resolveIdentityChange", payload, reply) }
    func removeCodeRequirement(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("removeCodeRequirement", payload, reply) }
    func recryptConfiguration(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("recryptConfiguration", payload, reply) }
    func logCategories(withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("logCategories", nil, reply) }
    func setLogCategory(payload: Data, withReply reply: @escaping @Sendable (Data?, String?) -> Void) { answer("setLogCategory", payload, reply) }
    func sendLateReplies() {
        lock.lock()
        let callbacks = replies
        replies.removeAll()
        lock.unlock()
        for reply in callbacks { reply(Data("[]".utf8), nil) }
    }
}
final class HoldingListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let listener = NSXPCListener.anonymous()
    let endpoint: HoldingEndpoint
    let pin: PeerCodePin
    init(endpoint: HoldingEndpoint, pin: PeerCodePin) {
        self.endpoint = endpoint
        self.pin = pin
        super.init()
        listener.delegate = self
        listener.resume()
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(pin.requirement)
        connection.exportedInterface = NSXPCInterface(with: AgentRPC.self)
        connection.remoteObjectInterface = NSXPCInterface(with: AgentChangeReceiver.self)
        endpoint.connection = connection
        connection.exportedObject = endpoint
        connection.resume()
        return true
    }
}

/// Expects `operation` to fail with a refusal that came from the service, whatever its kind.
func expectServiceRefusal(
    _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ operation: () async throws -> Void
) async {
    let error = await #expect(throws: AgentClientError.self, comment, sourceLocation: sourceLocation) { try await operation() }
    if case .service = error { return }
    Issue.record("service error expected, got \(String(describing: error))", sourceLocation: sourceLocation)
}
