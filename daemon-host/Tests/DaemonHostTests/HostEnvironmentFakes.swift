import Clocks
import Foundation
import FileSystemPort
import HTTPTransport
import PolicyCore
import PolicyService
import PolicyWire
import PolicyWireTestSupport
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Synchronization
import TrafficStats
import TrafficStatsTestSupport

@testable import DaemonHost

/// The online lists' server for one host under test: a handler answers every request through the HTTP port, as the URLProtocol stub
/// did, so the transport's own limits (HTTPS only, redirect hops, body cap) apply exactly as in production.
final class StubNetwork: @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
    }
    let transport = ScriptedHTTPTransport()
    private let lock = NSLock()
    private var handler: (@Sendable (HTTPRequest) -> Reply)?
    private var seen = 0

    init() {
        transport.respond { [unowned self] request in
            let handler = lock.withLock {
                seen += 1
                return self.handler
            }
            guard let reply = handler?(request) else { return .failure(.transport("cannot connect")) }
            return .response(status: reply.status, headers: reply.headers, body: reply.body)
        }
    }
    /// Replaces the handler and forgets the requests counted so far.
    func reset(_ handler: @escaping @Sendable (HTTPRequest) -> Reply) {
        lock.withLock {
            self.handler = handler
            seen = 0
        }
    }
    var requestCount: Int { lock.withLock { seen } }
}

extension HTTPRequest {
    func value(forHTTPHeaderField name: String) -> String? { headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value }
}

/// The test's clock: a `ManualClock` every loop and store of the host shares, with the spelling the tests use.
final class TestClock: Sendable {
    let manual = ManualClock()
    var now: Date { manual.now() }
    /// Moves the time forward (wall and elapsed) and wakes every loop whose deadline has passed.
    func advance(_ seconds: TimeInterval) { manual.advance(by: seconds) }
}

extension HostEnvironment {
    /// The five ports of a host under test: `clock`, the real file system (the tests work in real folders), `network`'s scripted
    /// transport, the live code-signing adapter (the tests admit their own process over real XPC) and an `admin` group of `admins`
    /// (the test's own user unless a test says otherwise). Every other seam is left to the host, as in production, unless a test sets it.
    static func testing(clock: TestClock = TestClock(), network: StubNetwork = StubNetwork(), admins: Set<UInt32> = [geteuid()]) -> HostEnvironment {
        HostEnvironment(
            clock: clock.manual, fileSystem: LiveFileSystem(), transport: network.transport, codeSigning: SecurityCodeSigning.shared,
            groupMembership: FixedGroupMembership.admins(admins), routers: FakeRouters(), networkServices: FakeNetworkServices(),
            loginSessions: FakeLoginSessions())
    }

    /// `testing` with the seams every host test replaces: no network monitor, no Wi-Fi names, an in-memory generation counter and a
    /// client origin that is always direct.
    static func quiet(clock: TestClock = TestClock(), network: StubNetwork = StubNetwork(), admins: Set<UInt32> = [geteuid()]) -> HostEnvironment {
        var environment = testing(clock: clock, network: network, admins: admins)
        environment.networkSource = FakePathSource()
        environment.wifiNames = NoWiFiNames()
        environment.generationCounter = InMemoryGenerationCounter()
        environment.originClassifier = FixedClientOrigin(.direct)
        return environment
    }
}

extension DaemonRuntime {
    /// How many loops of a started host keep a schedule between their turns: the clean-up of ended rules and, when switched on, the online
    /// lists and the geolocation database.
    nonisolated var scheduledLoops: Int { 1 + (subscriptions == nil ? 0 : 1) + (geoUpdates == nil ? 0 : 1) }
    /// Returns once every loop of the started host sleeps again, so whatever the last clock step woke has finished its turn. A schedule sleeps
    /// on the wall clock and on uptime at once, the service's tick and, without a pause, the end of one on uptime alone.
    func settled(on clock: TestClock) async { await clock.manual.waitForSleepers(2 + 2 * scheduledLoops) }
}

extension ScratchFolder {
    /// A fresh empty directory that only its owner can use, the mode the daemon's own folders have.
    func privateDirectory() throws -> URL {
        let url = try directory()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}

/// Lets a test await something a recorder receives (an XPC push) instead of polling for it: the recorder calls `notify()` after every
/// change, and each waiter's condition is checked then. The timeout is real time and only ends a wait for an event that never comes, so
/// a missing event fails instead of hanging.
final class EventSignal: @unchecked Sendable {
    private struct Waiter {
        let condition: @Sendable () -> Bool
        let continuation: CheckedContinuation<Bool, Never>
    }
    private let lock = NSLock()
    private var waiters: [UUID: Waiter] = [:]

    func notify() {
        let met = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            let ready = waiters.filter { $0.value.condition() }
            for id in ready.keys { waiters[id] = nil }
            return ready.values.map(\.continuation)
        }
        for continuation in met { continuation.resume(returning: true) }
    }

    private func expire(_ id: UUID) {
        let waiter = lock.withLock { waiters.removeValue(forKey: id) }
        waiter?.continuation.resume(returning: false)
    }

    /// True once `condition` holds, false when it did not within `timeout`.
    func wait(timeout: Duration = .seconds(5), until condition: @escaping @Sendable () -> Bool) async -> Bool {
        let id = UUID()
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self.expire(id)
        }
        let met = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let ready = lock.withLock { () -> Bool in
                if condition() { return true }
                waiters[id] = Waiter(condition: condition, continuation: continuation)
                return false
            }
            if ready { continuation.resume(returning: true) }
        }
        timer.cancel()
        return met
    }
}

/// A Keychain that always holds the same 32 bytes.
struct FixedKeychain: KeychainReadBackend {
    func read(_ request: KeychainReadRequest) throws -> Data { Data(repeating: 7, count: 32) }
}

/// A Keychain that records every request it is asked for and answers `bytes`, or throws `failure`.
final class RecordingKeychain: KeychainReadBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [KeychainReadRequest] = []
    let bytes: Data
    let failure: KeyProviderError?
    init(bytes: Data = Data(repeating: 7, count: 32), failure: KeyProviderError? = nil) {
        self.bytes = bytes
        self.failure = failure
    }
    func read(_ request: KeychainReadRequest) throws -> Data {
        lock.withLock { stored.append(request) }
        if let failure { throw failure }
        return bytes
    }
    var requests: [KeychainReadRequest] { lock.withLock { stored } }
}

final class FakePathSource: NetworkPathSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (ObservedPath) -> Void)?
    private(set) var starts = 0, cancels = 0
    func start(_ handler: @escaping @Sendable (ObservedPath) -> Void) {
        lock.withLock {
            self.handler = handler
            starts += 1
        }
    }
    func cancel() {
        lock.withLock {
            handler = nil
            cancels += 1
        }
    }
    func emit(_ path: ObservedPath) {
        let h = lock.withLock { handler }
        h?(path)
    }
}

/// A Wi-Fi namer that never knows a name.
struct NoWiFiNames: WiFiNetworkNaming {
    func ssid(forInterface name: String?) -> String? { nil }
}
struct FakeWiFi: WiFiNetworkNaming {
    let names: [String: String]
    func ssid(forInterface name: String?) -> String? { name.flatMap { names[$0] } }
}

/// The routers' hardware addresses by their address, as a test sets them, and how often they were asked for.
final class FakeRouters: RouterIdentifying {
    private struct State {
        var known: [String: String]
        var looks = 0
    }
    private let state: Mutex<State>
    private let signal = EventSignal()
    init(_ known: [String: String] = [:]) { state = Mutex(State(known: known)) }
    subscript(router: String) -> String? {
        get { state.withLock { $0.known[router] } }
        set { state.withLock { $0.known[router] = newValue } }
    }
    var looks: Int { state.withLock { $0.looks } }
    func hardwareAddress(ofRouter address: String, onInterface interface: String?) -> String? {
        let found = state.withLock { state in
            state.looks += 1
            return state.known[address]
        }
        signal.notify()
        return found
    }
    /// Returns once it was asked `count` times, or after five seconds.
    func waitFor(_ count: Int) async { _ = await signal.wait { [unowned self] in looks >= count } }
}

/// The network services as a test sets them.
final class FakeLoginSessions: LoginSessionSource {
    private let handler = Mutex<(@Sendable (Set<UInt32>?) -> Void)?>(nil)
    func start(_ handler: @escaping @Sendable (Set<UInt32>?) -> Void) {
        self.handler.withLock { $0 = handler }
        handler(nil)
    }
    func cancel() { handler.withLock { $0 = nil } }
    func emit(_ people: Set<UInt32>) { handler.withLock { $0 }?(people) }
    var isFollowed: Bool { handler.withLock { $0 != nil } }
}

final class FakeNetworkServices: NetworkServiceSource {
    private struct State {
        var current: NetworkServices
        var handler: (@Sendable (NetworkServices) -> Void)?
    }
    private let state: Mutex<State>
    init(_ current: NetworkServices = NetworkServices()) { state = Mutex(State(current: current)) }
    func start(_ handler: @escaping @Sendable (NetworkServices) -> Void) {
        let current = state.withLock { state in
            state.handler = handler
            return state.current
        }
        handler(current)
    }
    func cancel() { state.withLock { $0.handler = nil } }
    func emit(vpns: [VPNConnection] = [], uplink: ObservedPath? = nil) {
        let services = NetworkServices(vpns: vpns, uplink: uplink)
        let handler = state.withLock { state in
            state.current = services
            return state.handler
        }
        handler?(services)
    }
    var isFollowed: Bool { state.withLock { $0.handler != nil } }
}

final class Recorder: NSObject, AgentChangeReceiver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ChangeNotification] = []
    private let signal = EventSignal()
    func serviceDidChange(payload: Data) {
        guard let value = try? WireCoding.decoder.decode(ChangeNotification.self, from: payload) else { return }
        lock.withLock { stored.append(value) }
        signal.notify()
    }
    /// True once the pushes received satisfy `condition` (checked at every push), false after five seconds without.
    func waitFor(_ condition: @escaping @Sendable (Recorder) -> Bool) async -> Bool { await signal.wait { [unowned self] in condition(self) } }
    var received: [ChangeNotification] { lock.withLock { stored } }
    func contains(_ kind: ChangeKind) -> Bool { received.contains { $0.kinds.contains(kind) } }
    func clear() { lock.withLock { stored.removeAll() } }
}

final class ScriptedLiveness: ProcessLivenessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Bool] = [:]
    func set(_ id: String, alive: Bool) { lock.withLock { table[id] = alive } }
    func isAlive(instanceID: String) -> Bool? { lock.withLock { table[instanceID] } }
}
