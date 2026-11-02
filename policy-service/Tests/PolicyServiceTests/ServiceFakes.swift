import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import PolicyWire

@testable import PolicyService

extension ScratchFolder {
    /// A new empty directory only the owner may enter, as the stores expect their folder.
    func privateDirectory() throws -> URL {
        let url = try directory()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
}

struct StaticKeys: ConfigurationKeyProvider {
    let bytes: Data
    init(_ byte: UInt8 = 3) { bytes = Data(repeating: byte, count: 32) }
    func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: bytes) }
}

/// Two keys the tests can tell apart; any other identifier is unknown to the provider.
struct TwoKeys: ConfigurationKeyProvider {
    func key(for identifier: String) throws -> SymmetricKey {
        switch identifier {
        case "k1": return SymmetricKey(data: Data(repeating: 3, count: 32))
        case "k2": return SymmetricKey(data: Data(repeating: 9, count: 32))
        default: throw ConfigurationStoreError.invalidKey
        }
    }
}

/// The test's clock: a `ManualClock` that the coordinator, the stores and the ticker share, with the spelling the tests use.
final class MutableClock: Sendable {
    let manual: ManualClock
    init(_ time: Date = Date(timeIntervalSince1970: 1_800_000_000)) { manual = ManualClock(now: time) }
    var now: Date { manual.now() }
    /// Moves the time forward and wakes every sleeper whose deadline has passed.
    func advance(_ seconds: TimeInterval) { manual.advance(by: seconds) }
    var clock: any WallClock { manual }
}

extension TrustedFlowResolver {
    /// The live resolver without the responsibility lookup: the test runner's responsible process (Xcode, a terminal) would otherwise
    /// become the primary program of every flow the tests admit with their own token.
    static let ownProcess = TrustedFlowResolver(identity: ProcessIdentityResolver.live, responsible: .disabled)
}

/// Answers from a table; any other process is "unknown".
final class ScriptedLiveness: ProcessLivenessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Bool] = [:]
    init(_ table: [String: Bool] = [:]) { self.table = table }
    func set(_ instance: String, alive: Bool) {
        lock.lock()
        table[instance] = alive
        lock.unlock()
    }
    func isAlive(instanceID: String) -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return table[instanceID]
    }
}

/// In-memory stand-in for the host's subscription manager.
actor FakeSubscriptions: SubscriptionManaging {
    private var items: [String: SubscriptionInfo] = [:]
    private(set) var updates: [(String, Bool)] = []
    func list() throws -> [SubscriptionInfo] { items.values.sorted { $0.descriptor.id < $1.descriptor.id } }
    func storeStatus() throws -> SubscriptionStoreStatus { SubscriptionStoreStatus() }
    func add(_ descriptor: SubscriptionDescriptor) throws -> SubscriptionInfo {
        guard items[descriptor.id] == nil else { throw PolicyError.invalid("Duplicate online list id") }
        guard descriptor.url.hasPrefix("https://") else { throw PolicyError.invalid("Online list addresses must use HTTPS") }
        let info = SubscriptionInfo(descriptor: descriptor, phase: .neverUpdated)
        items[descriptor.id] = info
        return info
    }
    func remove(id: String, deleteRules: Bool) throws { guard items.removeValue(forKey: id) != nil else { throw PolicyError.invalid("Unknown online list") } }
    func setActive(id: String, active: Bool) throws -> SubscriptionInfo {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        info.descriptor.active = active
        info.phase = active ? .neverUpdated : .disabled
        items[id] = info
        return info
    }
    func setInterval(id: String, seconds: Double) throws -> SubscriptionInfo {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        info.descriptor.updateIntervalSeconds = seconds
        items[id] = info
        return info
    }
    func update(id: String, force: Bool) throws -> SubscriptionUpdateResult {
        guard var info = items[id] else { throw PolicyError.invalid("Unknown online list") }
        updates.append((id, force))
        info.phase = .upToDate
        info.ruleCount = 3
        info.lastSuccess = Date(timeIntervalSince1970: 1_800_000_000)
        items[id] = info
        return SubscriptionUpdateResult(info: info, outcome: .updated, applied: true, revision: 2)
    }
}

/// The service's own calls, for tests that act as a scheduler or set up state: they say `.internal` once here instead of at every
/// call. The service itself has no default authority (SRP-SVC-07).
extension ConfigurationService {
    @discardableResult
    func apply(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult { try await apply(change, as: .internal) }
    @discardableResult
    func updateSettings(_ change: SettingsChange) async throws -> UInt64 { try await updateSettings(change, as: .internal) }
    @discardableResult
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState { try await setActiveProfile(id, as: .internal) }
    func respond(_ reply: PromptReply, principal: AgentPrincipal) async throws -> PromptReplyResult {
        try await respond(reply, principal: principal, as: .internal)
    }
    func resolveIdentityChange(_ reply: IdentityChangeReply, principal: AgentPrincipal) async throws -> IdentityChangeResult {
        try await resolveIdentityChange(reply, principal: principal, as: .internal)
    }
    func removeCodeRequirement(key: String) async throws -> [CodeRequirementRecord] { try await removeCodeRequirement(key: key, as: .internal) }
    func recrypt(_ request: RecryptRequest) async throws -> RecryptResult { try await recrypt(request, as: .internal) }
}

/// Records the final decisions the coordinator makes.
final class DecisionRecorder: DecisionObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DecisionEvent] = []
    func decisionMade(_ event: DecisionEvent) {
        lock.lock()
        stored.append(event)
        lock.unlock()
    }
    var events: [DecisionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}
/// Apple is whatever the test says; counts the questions.
final class ScriptedApple: ApplePlatformVerifying, @unchecked Sendable {
    private let lock = NSLock()
    private var apple: Set<String>
    private var asked = 0
    init(_ apple: Set<String> = []) { self.apple = apple }
    func isAppleProgram(instanceID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        asked += 1
        return apple.contains(instanceID)
    }
    var questions: Int {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }
}
struct ScriptedAncestry: ProcessAncestryProviding {
    var chains: [String: [ProcessAncestor]]
    func ancestors(ofInstanceID instanceID: String) -> [ProcessAncestor]? { chains[instanceID] }
}
/// A full-size audit token text for a made-up process (only pid and pid version are meaningful).
func syntheticInstanceID(pid: Int32, version: UInt32 = 7) -> String {
    var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
    token.withUnsafeMutableBytes {
        $0.storeBytes(of: pid, toByteOffset: 20, as: Int32.self)
        $0.storeBytes(of: version, toByteOffset: 28, as: UInt32.self)
    }
    return InstanceToken.instanceID(token)
}

/// Several values written by callbacks on other threads and read (or changed atomically) by the test body. The shared `LockedBox` has
/// no `mutate`.
final class GuardedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func set(_ value: Value) {
        lock.lock()
        stored = value
        lock.unlock()
    }
    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        body(&stored)
        lock.unlock()
    }
}
