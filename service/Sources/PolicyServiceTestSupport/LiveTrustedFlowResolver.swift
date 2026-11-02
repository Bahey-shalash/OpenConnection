import PolicyService

extension TrustedFlowResolver {
    /// `live.resolve(input)`, for the tests of the client packages that run a real service and resolve their own token.
    public static func resolve(_ input: AuditFlowInput) throws -> ResolvedFlow { try live.resolve(input) }
}
