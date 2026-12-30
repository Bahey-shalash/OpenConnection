import Foundation
import PolicyCore
import PolicyWire
import Synchronization

/// The questions of whichever service is connected at the moment: a connection that breaks is replaced by another. Without one there are none.
public final class ServicePromptSource: PromptSource {
    private let service = Mutex<(any PromptSource)?>(nil)
    public init() {}
    public func setService(_ s: (any PromptSource)?) { service.withLock { $0 = s } }
    private var current: (any PromptSource)? { service.withLock { $0 } }
    private func connected() throws -> any PromptSource {
        guard let current else { throw StoreError.invalid(tr("The service is not connected.")) }
        return current
    }

    public func fetchRequests() async throws -> [AlertRequest] { try await current?.fetchRequests() ?? [] }
    public func storesRules(for request: AlertRequest) async -> Bool { await current?.storesRules(for: request) ?? false }
    public func respond(to request: AlertRequest, action: Action) async throws { try await connected().respond(to: request, action: action) }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?) async throws -> PromptOutcome {
        try await connected().respond(to: request, action: action, rule: rule)
    }
    public func respond(to request: AlertRequest, action: Action, rule: Rule?, rememberIdentity: Bool?) async throws -> PromptOutcome {
        try await connected().respond(to: request, action: action, rule: rule, rememberIdentity: rememberIdentity)
    }
    public func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
        try await connected().resolveIdentityChange(request, action: action)
    }
    public func cancelsViaService(_ request: AlertRequest) async -> Bool { await current?.cancelsViaService(request) ?? false }
    public func cancel(_ request: AlertRequest, includeOthers: Bool) async throws -> [UUID] {
        guard let current, await current.cancelsViaService(request) else { return [request.id] }
        return try await current.cancel(request, includeOthers: includeOthers)
    }
    public func cancelAllEnded() async throws -> [UUID] { try await current?.cancelAllEnded() ?? [] }
}
