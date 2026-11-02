import Clocks
import Foundation

public struct Resolution: Sendable {
    public let response: Data
    public let endpoint: ResolverEndpoint
    public let usedSecondary: Bool
}
/// Race primary against a secondary started on failure or after the configured200ms threshold.
/// First validated response wins; losers are cancelled. Neither this type nor transport edits OS DNS.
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
        return try await withThrowingTaskGroup(of: Resolution.self) { group in
            group.addTask { try await resolveWithinBudget(query, primary: primary, secondary: secondary, timeout: timeout) }
            group.addTask {
                try await clock.sleep(untilUptime: deadline)
                throw ResolverError.timeout
            }
            guard let result = try await group.next() else { throw ResolverError.allResolversFailed }
            group.cancelAll()
            return result
        }
    }
    private func resolveWithinBudget(_ query: Data, primary: ResolverEndpoint, secondary: ResolverEndpoint?, timeout: TimeInterval) async throws -> Resolution {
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
                    if case .success(let response) = result, (try? DNSValidation.response(response, for: query)) != nil {
                        group.cancelAll()
                        return Resolution(response: response, endpoint: primary, usedSecondary: false)
                    }
                    primaryFailure = result.failure ?? ResolverError.responseMismatch
                case .secondary(let result):
                    if case .success(let response) = result, (try? DNSValidation.response(response, for: query)) != nil {
                        group.cancelAll()
                        return Resolution(response: response, endpoint: secondary, usedSecondary: true)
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
                    throw Self.combinedFailure(primaryFailure, secondaryFailure)
                }
            }
            throw Self.combinedFailure(primaryFailure, secondaryFailure)
        }
    }
    /// When every resolver failed: a failed authentication (trust, name or pin) is reported as such, the primary's first, so a
    /// resolver that may be intercepted is not hidden behind "all resolvers failed" (BUG-RES-01); otherwise the combined failure.
    static func combinedFailure(_ primary: Error?, _ secondary: Error?) -> ResolverError {
        for failure in [primary, secondary] {
            if let typed = failure as? ResolverError, [.trustFailure, .pinMismatch, .invalidCertificate].contains(typed) { return typed }
        }
        return .allResolversFailed
    }
}

extension Result {
    fileprivate var failure: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }
}
