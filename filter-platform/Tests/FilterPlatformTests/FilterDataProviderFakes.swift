import Clocks
import Foundation
import Darwin
import Network
import ObjectiveC
import NetworkExtension
import PolicyWire
import PortsTestSupport
import SharedTestSupport
import Testing
@testable import FilterPlatform

/// `-[NEProvider init]` returns nil in a process without the Network Extension entitlement, so no provider subclass can be
/// created in a test. Route it to the framework's own `initAllowUnentitled:` once per process. This changes nothing in the
/// production code and only affects this test process.
enum EntitlementBypass {
    private static let once: Void = {
        let allow = NSSelectorFromString("initAllowUnentitled:")
        guard let method = class_getInstanceMethod(NEProvider.self, allow) else { return }
        typealias InitAllowingUnentitled = @convention(c) (AnyObject, Selector, Bool) -> AnyObject?
        let call = unsafeBitCast(method_getImplementation(method), to: InitAllowingUnentitled.self)
        let replacement: @convention(block) (AnyObject) -> AnyObject? = { object in call(object, allow, true) }
        class_replaceMethod(NEProvider.self, NSSelectorFromString("init"), imp_implementationWithBlock(replacement), "@@:")
    }()
    static func install() { _ = once }
}

/// A socket flow that answers from stored values, so the provider can be driven without the NetworkExtension framework.
@available(macOS 15.4, *)
final class StubSocketFlow: NEFilterSocketFlow, @unchecked Sendable {
    private let flowID: UUID
    private let token: Data?
    private let protocolNumber: Int32
    private let host: String
    init(
        id: UUID = UUID(), token: Data?, protocolNumber: Int32 = IPPROTO_TCP, host: String = "192.0.2.7"
    ) {
        flowID = id
        self.token = token
        self.protocolNumber = protocolNumber
        self.host = host
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("not decoded in tests") }
    override var identifier: UUID { flowID }
    override var sourceAppAuditToken: Data? { token }
    override var sourceProcessAuditToken: Data? { token }
    override var direction: NETrafficDirection { .outbound }
    override var socketFamily: Int32 { AF_INET }
    override var socketType: Int32 { protocolNumber == IPPROTO_TCP ? SOCK_STREAM : SOCK_DGRAM }
    override var socketProtocol: Int32 { protocolNumber }
    override var __remoteFlowEndpoint: nw_endpoint_t? { nw_endpoint_create_host(host, "443") }
    override var __localFlowEndpoint: nw_endpoint_t? { nil }
    override var remoteHostname: String? { nil }
}

/// An OS report that answers from stored values, so `handle(_:)` can be driven without the NetworkExtension framework.
@available(macOS 15.4, *)
final class StubFilterReport: NEFilterReport, @unchecked Sendable {
    private let reportedFlow: NEFilterFlow?
    private let reportedAction: NEFilterAction
    private let reportedEvent: NEFilterReport.Event
    private let inbound: Int
    private let outbound: Int
    init(flow: NEFilterFlow?, action: NEFilterAction, event: NEFilterReport.Event, inbound: Int = 0, outbound: Int = 0) {
        reportedFlow = flow
        reportedAction = action
        reportedEvent = event
        self.inbound = inbound
        self.outbound = outbound
        super.init()
    }
    required init?(coder: NSCoder) { fatalError("not decoded in tests") }
    override var flow: NEFilterFlow? { reportedFlow }
    override var action: NEFilterAction { reportedAction }
    override var event: NEFilterReport.Event { reportedEvent }
    override var bytesInboundCount: Int { inbound }
    override var bytesOutboundCount: Int { outbound }
}

/// A bridge the test drives by hand. `decide` either stays silent, answers at once, or leaves the completion for the test to call.
final class FakeDecisionBridge: DecisionBridge, @unchecked Sendable {
    /// `loseService`: the bridge reports a lost service from inside `decide` and never completes the flow itself.
    enum Answer { case silent, immediately(BridgeVerdict), loseService }
    struct Report: Equatable {
        let flowID: UUID
        let disposition: BridgeVerdict
        let sent: UInt64
        let received: UInt64
        let closed: Bool
    }
    private let lock = NSLock()
    private var _startError: Error?
    private var _answer: Answer
    private var _decided: [CapturedFlow] = []
    private var _waits: [UUID: EarlierWait] = [:]
    private var _completions: [UUID: (BridgeVerdict) -> Void] = [:]
    private var _cancelled: [UUID] = []
    private var _readmitted: [Readmitted] = []
    private var _reports: [Report] = []
    private var _stopCount = 0
    private var _startCount = 0
    private var _failureHandler: ((Set<UUID>) -> Void)?
    private var _endHandler: (([UUID]) -> Void)?
    private var _forgottenHandler: ((UUID) -> Void)?
    private var _failAtOnce: Bool
    init(answer: Answer = .silent, startError: Error? = nil, failAtOnce: Bool = false) {
        _answer = answer
        _startError = startError
        _failAtOnce = failAtOnce
    }
    var decided: [CapturedFlow] { lock.withLock { _decided } }
    /// What the provider said the flow had used of its time.
    func wait(of id: UUID) -> EarlierWait? { lock.withLock { _waits[id] } }
    var cancelled: [UUID] { lock.withLock { _cancelled } }
    var reports: [Report] { lock.withLock { _reports } }
    var stopCount: Int { lock.withLock { _stopCount } }
    var startCount: Int { lock.withLock { _startCount } }
    func completion(for id: UUID) -> ((BridgeVerdict) -> Void)? { lock.withLock { _completions[id] } }
    /// Loses the service, with an open question about these flows. Like the real bridge it reports that once and answers nothing.
    func fail(leaving openQuestions: Set<UUID> = []) {
        let handler = lock.withLock {
            defer { _failureHandler = nil }
            return _failureHandler
        }
        handler?(openQuestions)
    }
    /// The service ends running flows.
    func end(_ ids: [UUID]) { lock.withLock { _endHandler }?(ids) }
    func setEndHandler(_ handler: @escaping ([UUID]) -> Void) { lock.withLock { _endHandler = handler } }
    /// The service refused the first report of a flow it let go of.
    func forget(_ id: UUID) { lock.withLock { _forgottenHandler }?(id) }
    func setForgottenHandler(_ handler: @escaping (UUID) -> Void) { lock.withLock { _forgottenHandler = handler } }

    func start(completion: @escaping (Error?) -> Void) {
        let error = lock.withLock { () -> Error? in
            _startCount += 1
            return _startError
        }
        completion(error)
    }
    func decide(_ flow: CapturedFlow, after wait: EarlierWait, completion: @escaping (FlowAnswer) -> Void) {
        let answer = lock.withLock { () -> Answer in
            _decided.append(flow)
            _waits[flow.id] = wait
            _completions[flow.id] = { completion(FlowAnswer(verdict: $0)) }
            return _answer
        }
        switch answer {
        case .silent: break
        case .immediately(let verdict): completion(FlowAnswer(verdict: verdict))
        case .loseService: fail()
        }
    }
    /// A flow the provider asked about again, with what it said about it; the test answers it.
    struct Readmitted {
        let id: UUID
        let state: RunningFlow
        let answer: (FlowAnswer) -> Void
    }
    var readmitted: [Readmitted] { lock.withLock { _readmitted } }
    func readmit(_ flow: CapturedFlow, as state: RunningFlow, completion: @escaping (FlowAnswer) -> Void) {
        lock.withLock { _readmitted.append(Readmitted(id: flow.id, state: state, answer: completion)) }
    }
    func cancel(flowID: UUID) { lock.withLock { _cancelled.append(flowID) } }
    func report(flowID: UUID, disposition: BridgeVerdict, sent: UInt64, received: UInt64, closed: Bool, observedAt: Date) {
        lock.withLock { _reports.append(Report(flowID: flowID, disposition: disposition, sent: sent, received: received, closed: closed)) }
    }
    func stop() { lock.withLock { _stopCount += 1 } }
    func setFailureHandler(_ handler: @escaping (Set<UUID>) -> Void) {
        let isLost = lock.withLock { () -> Bool in
            _failureHandler = handler
            defer { _failAtOnce = false }
            return _failAtOnce
        }
        if isLost { fail() }
    }
}

/// The filter provider with its three outside edges replaced: the bridge factory, the settings call and `resumeFlow`.
@available(macOS 15.4, *)
class RecordingFilterProvider: FilterDataProvider, @unchecked Sendable {
    struct Resumed {
        let flowID: UUID
        let verdict: NEFilterVerdict
    }
    private let lock = NSLock()
    private let bridges: [FakeDecisionBridge]
    private var index = 0
    private var _resumed: [Resumed] = []
    private var _updated: [Resumed] = []
    private var _makeCount = 0
    private let configurationError: Error?
    /// `makeBridge` hands out the next bridge once the current one has been started; the last one repeats when the list is used up.
    init(
        bridges: [FakeDecisionBridge], configurationError: Error? = nil, clock: any WallClock = SystemClock(), failMode: FailModeState = FailModeState()
    ) {
        EntitlementBypass.install()
        self.bridges = bridges
        self.configurationError = configurationError
        super.init(failMode: failMode)
        self.clock = clock
    }
    var resumed: [Resumed] { lock.withLock { _resumed } }
    /// The running flows the provider changed, with the verdict it gave them.
    var updated: [Resumed] { lock.withLock { _updated } }
    var makeCount: Int { lock.withLock { _makeCount } }

    func noteAttempt() { lock.withLock { _makeCount += 1 } }
    override func makeBridge() throws -> DecisionBridge {
        noteAttempt()
        return try lock.withLock {
            if let configurationError { throw configurationError }
            while index < bridges.count - 1 && bridges[index].startCount > 0 { index += 1 }
            return bridges[index]
        }
    }
    override func apply(_ settings: NEFilterSettings?, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
    }
    override func resumeFlow(_ flow: NEFilterFlow, with verdict: NEFilterVerdict) {
        lock.withLock { _resumed.append(Resumed(flowID: flow.identifier, verdict: verdict)) }
    }
    override func update(_ flow: NEFilterSocketFlow, using verdict: NEFilterDataVerdict, for direction: NETrafficDirection) {
        lock.withLock { _updated.append(Resumed(flowID: flow.identifier, verdict: verdict)) }
    }

    /// Starts the provider and waits until it has made its first connection attempt and the provider's queue is quiet.
    func startAndWaitForBridge(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let started = Occurrence()
        let failure = LockedBox<Error?>(nil)
        startFilter { error in
            failure.value = error
            started.fulfill()
        }
        await started.wait(timeout: .seconds(5), "startFilter never completed", sourceLocation: sourceLocation)
        if let error = failure.value { throw error }
        await waitUntil("first bridge is made", sourceLocation: sourceLocation) { self.makeCount >= 2 }
        settle()
    }
    /// Yields between checks; records an issue when the condition does not hold within `seconds` of real time (a hang guard).
    func waitUntil(
        _ what: String, seconds: Double = 5, sourceLocation: SourceLocation = #_sourceLocation, _ condition: @escaping @Sendable () -> Bool
    ) async {
        await until(what, limit: seconds, sourceLocation: sourceLocation, condition)
    }
    func stopAndWait() async {
        let stopped = Occurrence()
        stopFilter(with: .userInitiated) { stopped.fulfill() }
        await stopped.wait(timeout: .seconds(5), "stopFilter never completed")
    }
    /// The provider's private serial queue, found by reflection (there is no seam for it).
    private var stateQueue: DispatchQueue {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let current = mirror {
            if let queue = current.children.first(where: { $0.label == "state" })?.value as? DispatchQueue { return queue }
            mirror = current.superclassMirror
        }
        preconditionFailure("FilterDataProvider no longer has a `state` queue")
    }
    /// Number of flows the provider is holding paused, read from its private table.
    var pendingCount: Int { stateQueue.sync { readPendingCount() } }
    private func readPendingCount() -> Int {
        var mirror: Mirror? = Mirror(reflecting: self)
        while let current = mirror {
            if let table = current.children.first(where: { $0.label == "pending" }) { return Mirror(reflecting: table.value).children.count }
            mirror = current.superclassMirror
        }
        preconditionFailure("FilterDataProvider no longer has a `pending` table")
    }
    /// Lets the time flows wait for a bridge run out, over an unreachable service and with a `ManualClock`: from here on a flow gets the fail
    /// mode's verdict at once. `makeBridge` is called once more on the way.
    func outlastTheHold(_ clock: ManualClock) async {
        let attempts = makeCount
        await clock.waitForSleepers()
        clock.advance(by: BridgeConnection.holdDuration)
        await waitUntil("the attempt that is due") { self.makeCount > attempts }
        settle()
    }
    /// Waits until everything already queued on the provider's serial queue, and what that work queues in turn, has run.
    func settle() {
        let queue = stateQueue
        for _ in 0..<6 { queue.sync {} }
    }
}

/// What a returned `NEFilterNewFlowVerdict` stands for. The class has no public accessor and its archive leaves out the pause
/// flag, so read the framework's own `_drop` and `_pause` flags by key.
enum VerdictKind: String {
    case allow, drop, pause
    static func of(_ verdict: NEFilterVerdict) -> VerdictKind? {
        guard let paused = verdict.value(forKey: "_pause") as? Bool, let dropped = verdict.value(forKey: "_drop") as? Bool else { return nil }
        if paused { return .pause }
        return dropped ? .drop : .allow
    }
}
