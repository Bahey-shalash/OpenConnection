import Foundation

/// How rules name one program, so that everything that writes rules for a program names it alike: by path, and by its developer's signature
/// where it has one. Any other signature is one that anybody can make.
public struct ProgramNames: Equatable, Sendable {
    public var path: IdentityPattern
    /// nil without a developer: an ad hoc signature, a certificate that Apple did not issue, or a part of macOS.
    public var signed: IdentityPattern?

    /// - Parameter isTrusted: whether the certificate comes from Apple. What a file says of itself is not enough.
    public init(path: String, codeIdentifier: String?, teamIdentifier: String?, isTrusted: Bool) {
        self.path = IdentityPattern(path: path)
        signed = isTrusted ? Self.signature(codeIdentifier, team: teamIdentifier) : nil
    }
    /// The program as the filter reported it.
    public init(_ process: ProcessIdentity) {
        self.init(
            path: process.path, codeIdentifier: process.codeIdentifier, teamIdentifier: process.teamIdentifier, isTrusted: process.signatureTrusted == true)
    }
    private static func signature(_ identifier: String?, team: String?) -> IdentityPattern? {
        guard let identifier, let team, !identifier.isEmpty, !team.isEmpty else { return nil }
        return IdentityPattern(codeIdentifier: identifier, teamIdentifier: team, requireTrustedSignature: true)
    }

    /// The rule for this program. A block takes two (`RulePair`), so that neither an update in place nor a copy in another folder gets past it.
    /// Anything else is by the signature alone, which nobody else can show, and by path only without one.
    public func rules(from rule: Rule) -> [Rule] {
        var first = rule
        guard rule.action == .deny else {
            first.process = signed ?? path
            return [first]
        }
        first.process = path
        guard let signed else { return [first] }
        var second = rule
        (second.id, second.process) = (rule.id + RulePair.suffix, signed)
        return [first, second]
    }
}
