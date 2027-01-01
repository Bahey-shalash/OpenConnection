import Clocks
import Foundation
import Darwin
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire
import Synchronization

// LuLu-style switches the coordinator applies around the rule engine (28 October 2026). Original design:
// - "Allow Apple programs" (`settings.general.allowApplePrograms`, default on) lets a flow no rule matched through when the program is Apple's.
// - "Block everything" (`settings.general.blockAllTraffic`, default off) denies every flow except loopback and the product's own processes.
// - The alert carries the socket owner's parent processes (`Prompt.ancestry`).
// All three read trusted kernel and Security facts (audit tokens, dynamic code checks, proc_pidinfo), never a path alone.

/// The settings the coordinator enforces on each flow. Built from `ServiceSettings` and pushed with `PolicyCoordinator.setControls`.
public struct TrafficControls: Equatable, Sendable {
    public var allowApplePrograms = true
    public var blockAllTraffic = false
    public var filterEnabled = true
    public init(allowApplePrograms: Bool = true, blockAllTraffic: Bool = false, filterEnabled: Bool = true) {
        self.allowApplePrograms = allowApplePrograms
        self.filterEnabled = filterEnabled
        self.blockAllTraffic = blockAllTraffic
    }
    public init(_ settings: ServiceSettings) {
        self.init(allowApplePrograms: settings.allowApplePrograms, blockAllTraffic: settings.blockAllTraffic, filterEnabled: settings.filterEnabled)
    }
    /// Decision texts the monitor shows.
    public static let appleAllowedReason = "Apple program allowed by setting"
    /// OpenConnection's own app, command line tool, filter and DNS proxy, and daemon: never asked about or blocked by the mode.
    public static let ownTrafficReason = "OpenConnection's own connection"
    public static let nameLookupReason = "Name lookup by macOS"
    /// The Focus of the program's owner holds questions: refused, and collected for a review.
    public static let heldReason = "Blocked: questions wait until the Focus ends"
    public static let runningReason = "Connected before the service could decide"
    /// macOS's resolver, which looks names up for every program.
    static let systemResolverPath = "/usr/sbin/mDNSResponder"
    public static let blockedReason = "Blocked: Block All Traffic is on"
}

// MARK: Apple programs

/// Says whether a process instance is Apple's. `instanceID` is `ProcessIdentity.instanceID` (`audit-token:` + base64 token).
public protocol ApplePlatformVerifying: Sendable {
    func isAppleProgram(instanceID: String) -> Bool
}

/// Production check: `CodeSignatureChecker.isAppleProgram`, which validates the running code dynamically and then requires
/// `anchor apple` or the kernel's platform-binary flag. An id that is not a full audit token, or a process that ended, is not Apple's.
/// Answers are remembered for a minute (a process instance never comes back, and SecCode validation is not free).
public final class AuditTokenAppleVerifier: ApplePlatformVerifying, Sendable {
    private let checker: CodeSignatureChecker
    private let timeToLive: TimeInterval
    private let capacity: Int
    private let clock: any WallClock
    private let answers = Mutex<[String: (value: Bool, at: Date)]>([:])
    public init(checker: CodeSignatureChecker, timeToLive: TimeInterval = 60, capacity: Int = 2048, clock: any WallClock) {
        self.checker = checker
        self.timeToLive = timeToLive
        self.capacity = max(1, capacity)
        self.clock = clock
    }
    public func isAppleProgram(instanceID: String) -> Bool {
        guard let token = InstanceToken.data(instanceID) else { return false }
        let now = clock.now()
        if let hit = answers.withLock({ $0[instanceID] }), (0..<timeToLive).contains(now.timeIntervalSince(hit.at)) { return hit.value }
        let value = checker.isAppleProgram(auditToken: token)
        answers.withLock { answers in
            if answers.count >= capacity {
                answers = answers.filter { (0..<timeToLive).contains(now.timeIntervalSince($0.value.at)) }
                if answers.count >= capacity { answers.removeAll() }
            }
            answers[instanceID] = (value, now)
        }
        return value
    }
}

/// Reading the audit token back out of `ProcessIdentity.instanceID`. The id was built from the kernel-supplied token by `AuditProcessIdentity`.
enum InstanceToken {
    static let prefix = "audit-token:"
    static func data(_ instanceID: String) -> Data? {
        guard instanceID.hasPrefix(prefix), let token = Data(base64Encoded: String(instanceID.dropFirst(prefix.count))),
            token.count == AuditProcessIdentity.auditTokenByteCount
        else { return nil }
        return token
    }
    static func subject(_ instanceID: String) -> AuditSubject? { data(instanceID).flatMap { try? AuditProcessIdentity.inspectToken($0) } }
    static func instanceID(_ token: Data) -> String { prefix + token.base64EncodedString() }
}

// MARK: Block everything

/// Who still gets through when "block everything" is on, so the machine can recover: loopback, the product's own processes and
/// the DNS proxy's upstream traffic (the proxy runs inside the filter's system extension, which is one of the listed identities).
/// A process is matched by team identifier plus code identifier, both only when the service validated the signature against the
/// running code (`TrustedFlowResolver` leaves them nil otherwise), or by being the service process itself. Never by path.
/// A flow whose socket owner and responsible app (the helper, when there is one) are not both exempt is blocked.
public struct BlockAllExemptions: Equatable, Sendable {
    public struct Identity: Equatable, Sendable {
        public var team: String
        public var codeIdentifiers: Set<String>
        public init(team: String, codeIdentifiers: Set<String>) {
            self.team = team
            self.codeIdentifiers = codeIdentifiers
        }
    }
    public struct ProcessKey: Equatable, Sendable {
        public var pid: Int32, pidVersion: UInt32
        public init(pid: Int32, pidVersion: UInt32) {
            self.pid = pid
            self.pidVersion = pidVersion
        }
    }
    public var identities: [Identity]
    /// The service process itself (pid and pid version, so a reused pid is not mistaken for it).
    public var service: ProcessKey?
    public init(identities: [Identity] = [], service: ProcessKey? = nil) {
        self.identities = identities
        self.service = service
    }

    /// The product's identities: the app and command line tool (agent pin), the filter extension (which also hosts the DNS proxy), and this
    /// process, which is the daemon.
    public static func openConnection(agentTeam: String, agentBundleIdentifiers: [String], providerTeam: String, providerBundleIdentifier: String)
        -> BlockAllExemptions
    {
        var current: ProcessKey?
        if let token = try? AuditProcessIdentity.currentProcessAuditToken(), let subject = try? AuditProcessIdentity.inspectToken(token) {
            current = ProcessKey(pid: subject.pid, pidVersion: subject.pidVersion)
        }
        return BlockAllExemptions(
            identities: [
                Identity(team: agentTeam, codeIdentifiers: Set(agentBundleIdentifiers)),
                Identity(team: providerTeam, codeIdentifiers: [providerBundleIdentifier])
            ], service: current)
    }

    public func exempts(_ flow: Flow) -> Bool {
        if Self.isLoopback(flow.remoteAddress) { return true }
        return ([flow.process] + (flow.helper.map { [$0] } ?? [])).allSatisfy(exempts)
    }
    func exempts(_ process: ProcessIdentity) -> Bool {
        if let service, let id = process.instanceID, let subject = InstanceToken.subject(id), subject.pid == service.pid,
            subject.pidVersion == service.pidVersion
        {
            return true
        }
        guard let team = process.teamIdentifier, let code = process.codeIdentifier else { return false }
        return identities.contains { $0.team == team && $0.codeIdentifiers.contains(code) }
    }
    /// 127.0.0.0/8, ::1 and the IPv4-mapped form of 127.0.0.0/8, as the flow's canonical address text.
    static func isLoopback(_ address: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
        guard address.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        if bytes == [UInt8](repeating: 0, count: 15) + [1] { return true }
        return bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff && bytes[12] == 127
    }
}

// MARK: Process ancestry

public protocol ProcessAncestryProviding: Sendable {
    /// The parents of the process instance, nearest first, at most `KernelProcessAncestry.maximumLevels`, ending at launchd (pid 1) when it is
    /// reached. nil when the chain cannot be established.
    func ancestors(ofInstanceID instanceID: String) -> [ProcessAncestor]?
}

/// Walks `proc_pidinfo` parent pids (`ProcessAncestryClassifier.systemLookup`). The starting process must still be the instance the audit token
/// names (so a reused pid is never walked); a parent that exited before the walk makes the chain end where it is (the kernel reparents to launchd).
public struct KernelProcessAncestry: ProcessAncestryProviding {
    public static let maximumLevels = 8
    private let lookup: @Sendable (Int32) -> ProcessAncestryClassifier.Entry?
    private let isCurrent: @Sendable (String) -> Bool
    /// The kernel's parent pids, with `liveness` telling whether the starting process is still the instance its token names.
    public init(liveness: any ProcessLivenessChecking) {
        self.init(lookup: ProcessAncestryClassifier.systemLookup, isCurrent: { liveness.isAlive(instanceID: $0) != false })
    }
    public init(lookup: @escaping @Sendable (Int32) -> ProcessAncestryClassifier.Entry?, isCurrent: @escaping @Sendable (String) -> Bool) {
        self.lookup = lookup
        self.isCurrent = isCurrent
    }
    public func ancestors(ofInstanceID instanceID: String) -> [ProcessAncestor]? {
        guard let subject = InstanceToken.subject(instanceID), isCurrent(instanceID), let start = lookup(subject.pid) else { return nil }
        var chain: [ProcessAncestor] = []
        var seen: Set<Int32> = [subject.pid]
        var parent = start.parent
        while chain.count < Self.maximumLevels, parent > 0, seen.insert(parent).inserted {
            let entry = lookup(parent)
            guard entry != nil || parent == 1 else { break }
            chain.append(ProcessAncestor(pid: parent, path: entry?.path))
            if parent == 1 { break }
            parent = entry?.parent ?? 0
        }
        return chain.isEmpty ? nil : chain
    }
}
