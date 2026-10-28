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
    public init(transport: any DNSExchangeTransport = NetworkDNSTransport(), secondaryDelay: TimeInterval = 0.2) throws {
        guard secondaryDelay.isFinite, secondaryDelay >= 0, secondaryDelay <= 60 else { throw ResolverError.invalidEndpoint }
        self.transport = transport
        self.secondaryDelay = secondaryDelay
    }
    private enum Event { case primary(Result<Data, Error>), secondary(Result<Data, Error>), startSecondary }
    public func resolve(_ query: Data, primary: ResolverEndpoint, secondary: ResolverEndpoint? = nil, timeout: TimeInterval = 5) async throws -> Resolution {
        try DNSValidation.timeout(timeout)
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: Resolution.self) { group in
            group.addTask { try await resolveWithinBudget(query, primary: primary, secondary: secondary, timeout: timeout) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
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
        let started = DispatchTime.now().uptimeNanoseconds
        return try await withThrowingTaskGroup(of: Event.self) { group in
            group.addTask {
                do { return .primary(.success(try await transport.exchange(query, endpoint: primary, timeout: timeout))) } catch {
                    return .primary(.failure(error))
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(secondaryDelay * 1_000_000_000))
                return .startSecondary
            }
            var secondaryStarted = false
            var primaryFailed = false
            var secondaryFailed = false
            func remaining() -> TimeInterval { max(0.000_001, timeout - Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000) }
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .primary(let result):
                    if case .success(let response) = result, (try? DNSValidation.response(response, for: query)) != nil {
                        group.cancelAll()
                        return Resolution(response: response, endpoint: primary, usedSecondary: false)
                    }
                    primaryFailed = true
                case .secondary(let result):
                    if case .success(let response) = result, (try? DNSValidation.response(response, for: query)) != nil {
                        group.cancelAll()
                        return Resolution(response: response, endpoint: secondary, usedSecondary: true)
                    }
                    secondaryFailed = true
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
                if primaryFailed && secondaryFailed {
                    group.cancelAll()
                    throw ResolverError.allResolversFailed
                }
            }
            throw ResolverError.allResolversFailed
        }
    }
}
