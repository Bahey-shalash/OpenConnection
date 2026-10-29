import Foundation
import AuditTokenSupport

/// The process the system holds responsible for a socket owner: the app behind an XPC service, WebKit networking process
/// or spawned helper such as ssh (what Little Snitch shows as "App via helper"). Answers come from the kernel's
/// responsibility record, never from a guess; every failure returns nil.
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
        public static func kernel(resolver: any ProcessIdentityResolving) -> Environment {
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
                isAlive: { AuditProcessIdentity.kernelExecutablePath($0) != nil },
                resolve: { try? resolver.resolve(auditToken: $0) })
        }
    }

    /// Identity of the process responsible for the process the (already trusted) audit token names, or nil when it is the
    /// process itself, launchd, unavailable, or cannot be proven to be the same instance the kernel reported.
    public static func identity(forAuditToken token: Data, environment: Environment = .live) -> ResolvedProcessIdentity? {
        guard let subject = try? AuditProcessIdentity.inspectToken(token) else { return nil }
        return identity(for: subject, token: token, environment: environment)
    }

    static func identity(for subject: AuditSubject, token: Data, environment env: Environment) -> ResolvedProcessIdentity? {
        let child = subject.pid
        guard let responsible = env.responsiblePID(child), responsible > 1, responsible != child else { return nil }
        // PIDs are reused. Bracket the whole lookup with start times: the instance behind `responsible` must not change
        // while its task name port is read, and a recycled pid would start after the child, which no real parent can.
        guard let childStart = env.startMicros(child), let responsibleStart = env.startMicros(responsible),
            responsibleStart <= childStart
        else { return nil }
        guard let responsibleToken = env.auditToken(responsible),
            let responsibleSubject = try? AuditProcessIdentity.inspectToken(responsibleToken),
            responsibleSubject.pid == responsible
        else { return nil }
        // The token must be the one process whose start time we just validated, the kernel must still report the same
        // responsible, and the socket owner's own token must still name a live process (same pid version).
        guard env.startMicros(responsible) == responsibleStart, env.startMicros(child) == childStart,
            env.responsiblePID(child) == responsible, env.isAlive(token), env.isAlive(responsibleToken)
        else { return nil }
        // Full-token Security lookup rejects any pid-version mismatch; there is no pid fallback.
        guard let identity = env.resolve(responsibleToken), identity.subject.pid == responsible,
            identity.subject.pidVersion == responsibleSubject.pidVersion
        else { return nil }
        return identity
    }
}
