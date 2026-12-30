import Foundation
import PolicyWire

/// The Focus of the caller's own user, which macOS tells the app alone.
extension AgentClient {
    /// `at` is when macOS reported the change, in seconds since 1970. The reply is what holds now: a change that came late changes nothing.
    public func setFocus(_ choice: FocusChoice, at: TimeInterval) async throws -> FocusStatus {
        let payload = try WireCoding.encoder.encode(FocusChange(choice, at: at))
        return try await call { proxy, reply in Self.optional(proxy.setFocus?(payload: payload, withReply: reply), else: reply) }
    }
    public func focusStatus() async throws -> FocusStatus {
        try await call { proxy, reply in Self.optional(proxy.focusStatus?(withReply: reply), else: reply) }
    }
    /// The questions held during a Focus, oldest first. The service forgets them with this call.
    public func takeHeldQuestions() async throws -> [Prompt] {
        let prompts: [Prompt] = try await call { proxy, reply in Self.optional(proxy.takeHeldQuestions?(withReply: reply), else: reply) }
        guard prompts.allSatisfy(mayAnswer) else { throw AgentClientError.unauthorizedReply }
        return prompts
    }
}
