import Clocks
import Foundation
import Synchronization

public struct Resolution: Sendable {
    public let response: Data
    public let endpoint: ResolverEndpoint
    public let usedSecondary: Bool
}
/// Race primary against a secondary started on failure or after the configured200ms threshold.
/// First validated response wins; losers are cancelled. A server that could not or would not look the name up has not answered: its response
/// counts only when no other server has a better one. Neither this type nor transport edits OS DNS.
public struct FailoverResolver: Sendable {
    let transport: any DNSExchangeTransport
    public let secondaryDelay: TimeInterval
    /// The time of the overall deadline and of the secondary delay; tests pass a `ManualClock`.
    let clock: any WallClock
    public init(transport: any DNSExchangeTransport = NetworkDNSTransport(), secondaryDelay: TimeInterval = 0.2, clock: any WallClock = SystemClock()) throws {
        guard secondaryDelay.isFinite, secondaryDelay >= 0, secondaryDelay <= 60 else { throw ResolverError.invalidEndpoint }
        self.transport = transport
        self.secondaryDelay = secondaryDelay
        self.clock = clock
    }
    private enum Event { case primary(Result<Data, Error>), secondary(Result<Data, Error>), startSecondary }
    public func resolve(_ query: Data, primary: ResolverEndpoint, secondary: ResolverEndpoint? = nil, timeout: TimeInterval = 5) async throws -> Resolution {
        try DNSValidation.timeout(timeout)
        try Task.checkCancellation()
        let deadline = clock.uptime() + timeout
        let soFar = Shortfall()
        return try await withThrowingTaskGroup(of: Resolution.self) { group in
            group.addTask { try await resolveWithinBudget(query, primary: primary, secondary: secondary, timeout: timeout, soFar: soFar) }
            group.addTask {
                try await clock.sleep(untilUptime: deadline)
                if let response = soFar.response { return response }
                throw soFar.error ?? ResolverError.timeout
            }
            guard let result = try await group.next() else { throw ResolverError.allResolversFailed }
            group.cancelAll()
            return result
        }
    }
    private func resolveWithinBudget(
        _ query: Data, primary: ResolverEndpoint, secondary: ResolverEndpoint?, timeout: TimeInterval, soFar: Shortfall
    ) async throws -> Resolution {
        let query = Data(query)
        try DNSValidation.query(query)
        try primary.validate()
        try secondary?.validate()
        try DNSValidation.timeout(timeout)
        try Task.checkCancellation()
        guard let secondary else {
            let response = try await transport.exchange(query, endpoint: primary, timeout: timeout)
            try DNSValidation.response(response, for: query)
            return Resolution(response: response, endpoint: primary, usedSecondary: false)
        }
        let started = clock.uptime()
        let secondaryAt = clock.uptime() + secondaryDelay
        return try await withThrowingTaskGroup(of: Event.self) { group in
            group.addTask {
                do { return .primary(.success(try await transport.exchange(query, endpoint: primary, timeout: timeout))) } catch {
                    return .primary(.failure(error))
                }
            }
            group.addTask {
                try await clock.sleep(untilUptime: secondaryAt)
                return .startSecondary
            }
            var secondaryStarted = false
            var primaryFailure: Error?
            var secondaryFailure: Error?
            func remaining() -> TimeInterval { max(0.000_001, timeout - (clock.uptime() - started)) }
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .primary(let result):
                    if let answer = soFar.answer(in: result, to: query, from: primary, isSecondary: false) {
                        group.cancelAll()
                        return answer
                    }
                    primaryFailure = result.failure ?? ResolverError.responseMismatch
                case .secondary(let result):
                    if let answer = soFar.answer(in: result, to: query, from: secondary, isSecondary: true) {
                        group.cancelAll()
                        return answer
                    }
                    secondaryFailure = result.failure ?? ResolverError.responseMismatch
                case .startSecondary: break
                }
                if !secondaryStarted {
                    secondaryStarted = true
                    let budget = remaining()
                    group.addTask {
                        do { return .secondary(.success(try await transport.exchange(query, endpoint: secondary, timeout: budget))) } catch {
                            return .secondary(.failure(error))
                        }
                    }
                }
                if let primaryFailure, let secondaryFailure {
                    group.cancelAll()
                    if let response = soFar.response { return response }
                    throw Self.combinedFailure(primaryFailure, secondaryFailure)
                }
            }
            throw Self.combinedFailure(primaryFailure, secondaryFailure)
        }
    }
    /// When every resolver failed: a failed authentication (trust, name or pin) is reported as such, the primary's first, so a
    /// resolver that may be intercepted is not hidden behind "all resolvers failed" (BUG-RES-01); otherwise the combined failure.
    static func combinedFailure(_ primary: Error?, _ secondary: Error?) -> ResolverError {
        authenticationFailure(primary) ?? authenticationFailure(secondary) ?? .allResolversFailed
    }
    static func authenticationFailure(_ error: Error?) -> ResolverError? {
        guard let typed = error as? ResolverError, [.trustFailure, .pinMismatch, .invalidCertificate].contains(typed) else { return nil }
        return typed
    }
}

/// What one resolution has to show for itself while no server has answered.
private final class Shortfall: Sendable {
    private let state = Mutex<(response: Resolution?, error: ResolverError?)>((nil, nil))
    /// The first response of a server that did not look the name up.
    var response: Resolution? { state.withLock { $0.response } }
    /// The first failed authentication, so that the deadline does not report such a server as merely slow.
    var error: ResolverError? { state.withLock { $0.error } }

    /// The answer in `result`. nil when there is none; then what the server did instead is kept.
    func answer(in result: Result<Data, Error>, to query: Data, from endpoint: ResolverEndpoint, isSecondary: Bool) -> Resolution? {
        guard case .success(let data) = result, let message = try? DNSValidation.response(data, for: query) else {
            if let error = FailoverResolver.authenticationFailure(result.failure) { state.withLock { $0.error = $0.error ?? error } }
            return nil
        }
        let resolution = Resolution(response: data, endpoint: endpoint, usedSecondary: isSecondary)
        guard Self.refusals.contains(message.responseCode) else { return resolution }
        state.withLock { $0.response = $0.response ?? resolution }
        return nil
    }
    /// SERVFAIL, NOTIMP and REFUSED, the codes after which macOS asks its next server too.
    private static let refusals: Set<UInt16> = [2, 4, 5]
}

extension Result {
    fileprivate var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
