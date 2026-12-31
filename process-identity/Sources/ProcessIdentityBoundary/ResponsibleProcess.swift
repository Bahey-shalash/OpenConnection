import Foundation
import AuditTokenSupport
import Clocks
import os

/// Why `ResponsibleProcess` named no other process.
public enum ResponsibleProcessMiss: Error, Equatable, Sendable {
    /// The kernel's answer: the process answers for itself, or launchd does. There is no one to name.
    case ownResponsible, launchd
    /// Everything below is a failure: another process may be responsible but could not be named.
    case invalidToken(IdentityResolutionError)
    case noResponsibleRecord
    case startTimeUnavailable
    /// The pid of the responsible process now belongs to one younger than the child, so it was reused.
    case startedAfterChild
    case tokenUnavailable
    case tokenForAnotherProcess
    case changedDuringLookup
    case exited
    case identityUnavailable
    case identityMismatch

    public var isFailure: Bool { self != .ownResponsible && self != .launchd }
}

/// The process the system holds responsible for a socket owner: the app behind an XPC service, WebKit networking process
/// or spawned helper such as ssh (what Little Snitch shows as "App via helper"). Answers come from the kernel's
/// responsibility record, never from a guess; every failure returns nil, and `lookup` says which it was.
public enum ResponsibleProcess {
    /// Kernel and libsystem lookups the decision logic depends on; injectable so the logic is testable without live processes.
    public struct Environment: Sendable {
        public var responsiblePID: @Sendable (Int32) -> Int32?
        /// Audit token of the process currently behind a pid (task name port).
        public var auditToken: @Sendable (Int32) -> Data?
        /// Process start time in microseconds for the process currently behind a pid.
        public var startMicros: @Sendable (Int32) -> UInt64?
        /// Whether the full token (pid and pid version) still names a live process.
        public var isAlive: @Sendable (Data) -> Bool
        public var resolve: @Sendable (Data) -> ResolvedProcessIdentity?
        public init(
            responsiblePID: @escaping @Sendable (Int32) -> Int32?, auditToken: @escaping @Sendable (Int32) -> Data?,
            startMicros: @escaping @Sendable (Int32) -> UInt64?, isAlive: @escaping @Sendable (Data) -> Bool,
            resolve: @escaping @Sendable (Data) -> ResolvedProcessIdentity?
        ) {
            self.responsiblePID = responsiblePID
            self.auditToken = auditToken
            self.startMicros = startMicros
            self.isAlive = isAlive
            self.resolve = resolve
        }

        public static let live = kernel(resolver: ProcessIdentityResolver.live)

        /// The kernel lookups, with `resolver` deciding the identity of the responsible process.
        public static func kernel(resolver: any ProcessIdentityResolving, clock: any WallClock = SystemClock()) -> Environment {
            Environment(
                responsiblePID: { pid in
                    let r = oc_responsible_pid_for_pid(pid)
                    return r > 0 ? r : nil
                },
                auditToken: { pid in
                    var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
                    let result = token.withUnsafeMutableBytes { oc_audit_token_for_pid(pid, $0.baseAddress, $0.count) }
                    return result == 0 ? token : nil
                },
                startMicros: { pid in
                    var micros: UInt64 = 0
                    return oc_process_start_micros(pid, &micros) == 0 ? micros : nil
                },
                // Not the executable's path: the kernel has none once a running program has deleted its file.
                isAlive: { SecurityCodeSigning.shared.kernelCodeStatus(auditToken: $0) != nil },
                resolve: { resolved($0, by: resolver, at: clock.now()) })
        }

        /// A program that deleted its own file is still the one responsible, named by the path it had or, when nobody saw it before, by none. One
        /// that ended meanwhile, as the app of a helper may, is not such a program.
        private static func resolved(_ token: Data, by resolver: any ProcessIdentityResolving, at time: Date) -> ResolvedProcessIdentity? {
            do {
                return try resolver.resolve(auditToken: token)
            } catch {
                logger.notice("Responsible process identity lookup failed: \(String(describing: error), privacy: .public)")
                guard case .guestLookupFailed(let status) = error, let subject = try? AuditProcessIdentity.inspectToken(token) else { return nil }
                let path = resolver.lastKnownPath(auditToken: token)
                guard path != nil || SecurityCodeSigning.shared.kernelCodeStatus(auditToken: token) != nil else { return nil }
                return .unidentified(subject: subject, executablePath: path, status: status, resolvedAt: time)
            }
        }
    }

    private static let logger = Logger(subsystem: "local.openconnection", category: "policy")

    /// Writes a failure to the log, without naming any process. A process that ended or changed during the lookup is an expected
    /// race, so it is logged quietly.
    public static let logMiss: @Sendable (ResponsibleProcessMiss) -> Void = { miss in
        let reason = String(describing: miss)
        switch miss {
        case .exited, .changedDuringLookup: logger.info("No responsible process named: \(reason, privacy: .public)")
        default: logger.notice("No responsible process named: \(reason, privacy: .public)")
        }
    }

    /// Identity of the process responsible for the process the (already trusted) audit token names, or nil when it is the
    /// process itself, launchd, unavailable, or cannot be proven to be the same instance the kernel reported. A failure (not the
    /// first two) is passed to `log`.
    public static func identity(
        forAuditToken token: Data, environment: Environment = .live, log: (ResponsibleProcessMiss) -> Void = ResponsibleProcess.logMiss
    ) -> ResolvedProcessIdentity? {
        switch lookup(forAuditToken: token, environment: environment) {
        case .success(let identity): return identity
        case .failure(let miss):
            if miss.isFailure { log(miss) }
            return nil
        }
    }

    /// `identity` with the reason when there is none. It logs nothing itself.
    public static func lookup(forAuditToken token: Data, environment env: Environment = .live) -> Result<ResolvedProcessIdentity, ResponsibleProcessMiss> {
        let subject: AuditSubject
        do { subject = try AuditProcessIdentity.inspectToken(token) } catch { return .failure(.invalidToken(error)) }
        let child = subject.pid
        guard let responsible = env.responsiblePID(child), responsible > 0 else { return .failure(.noResponsibleRecord) }
        guard responsible != child else { return .failure(.ownResponsible) }
        guard responsible > 1 else { return .failure(.launchd) }
        // PIDs are reused. Bracket the whole lookup with start times: the instance behind `responsible` must not change
        // while its task name port is read, and a recycled pid would start after the child, which no real parent can.
        guard let childStart = env.startMicros(child), let responsibleStart = env.startMicros(responsible) else {
            return .failure(.startTimeUnavailable)
        }
        guard responsibleStart <= childStart else { return .failure(.startedAfterChild) }
        guard let responsibleToken = env.auditToken(responsible) else { return .failure(.tokenUnavailable) }
        let responsibleSubject: AuditSubject
        do { responsibleSubject = try AuditProcessIdentity.inspectToken(responsibleToken) } catch { return .failure(.invalidToken(error)) }
        guard responsibleSubject.pid == responsible else { return .failure(.tokenForAnotherProcess) }
        // The token must be the one process whose start time we just validated, the kernel must still report the same
        // responsible, and the socket owner's own token must still name a live process (same pid version).
        guard env.startMicros(responsible) == responsibleStart, env.startMicros(child) == childStart,
            env.responsiblePID(child) == responsible
        else { return .failure(.changedDuringLookup) }
        guard env.isAlive(token), env.isAlive(responsibleToken) else { return .failure(.exited) }
        // Full-token Security lookup rejects any pid-version mismatch; there is no pid fallback.
        guard let identity = env.resolve(responsibleToken) else { return .failure(.identityUnavailable) }
        guard identity.subject.pid == responsible, identity.subject.pidVersion == responsibleSubject.pidVersion else {
            return .failure(.identityMismatch)
        }
        return .success(identity)
    }
}
