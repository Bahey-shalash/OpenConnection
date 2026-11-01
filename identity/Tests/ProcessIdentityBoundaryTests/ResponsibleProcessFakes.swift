import Foundation

@testable import ProcessIdentityBoundary

/// Doubles for `ResponsibleProcessTests`: scripted kernel lookups in place of live processes.
enum ResponsibleProcessFakes {
    /// Fixture token in the documented audit_token_t word order (auid, euid, egid, ruid, rgid, pid, asid, pidversion); asserted through libbsm.
    static func token(pid: Int32, version: UInt32 = 1, euid: UInt32 = 501, asid: UInt32 = 100008) -> Data {
        let words: [UInt32] = [euid, euid, 20, euid, 20, UInt32(pid), asid, version]
        return words.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func identity(_ token: Data, path: String? = "/Applications/App.app/Contents/MacOS/App") throws -> ResolvedProcessIdentity {
        ResolvedProcessIdentity(
            subject: try AuditProcessIdentity.inspectToken(token), executablePath: path, codeIdentifier: nil, teamIdentifier: nil,
            codeDirectoryHash: nil, dynamicCodeStatus: nil,
            signature: SignatureAssessment(
                validity: .unknown, validationStatus: 0, developerTrust: .notEvaluated, metadataStatus: 0, metadataValidatedAgainstRunningCode: false),
            resolvedAt: Date(), limitations: [])
    }

    /// Child 200 owned by responsible 100; both alive; the parent started first.
    static func environment(
        responsible: Int32? = 100, starts: @escaping @Sendable (Int32, Int) -> UInt64? = { pid, _ in pid == 100 ? 1_000 : 2_000 },
        tokenFor: @escaping @Sendable (Int32) -> Data? = { token(pid: $0, version: 7) },
        alive: @escaping @Sendable (Data) -> Bool = { _ in true },
        resolve: (@Sendable (Data) -> ResolvedProcessIdentity?)? = nil
    ) -> ResponsibleProcess.Environment {
        let counter = Counter()
        return ResponsibleProcess.Environment(
            responsiblePID: { _ in responsible }, auditToken: tokenFor,
            startMicros: { starts($0, counter.next($0)) }, isAlive: alive,
            resolve: resolve ?? { try? identity($0, path: "/Applications/Parent.app/Contents/MacOS/Parent") })
    }

    /// How many times each pid was asked about, so a double can answer differently the second time.
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var seen: [Int32: Int] = [:]
        func next(_ pid: Int32) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let n = seen[pid, default: 0]
            seen[pid] = n + 1
            return n
        }
    }
}
