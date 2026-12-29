import Foundation
import PolicyCore
import PolicyWire

/// The rule a program's suggestion becomes. The service writes it field by field, so nothing the caller sends reaches the owner's list
/// except what the owner is asked about, and it is off.
enum RuleProposals {
    /// How many suggestions of one user may wait, so a program cannot bury the owner in them.
    static let maximumWaiting = 20
    private static let maximumPathBytes = 4_096
    private static let maximumIdentifierBytes = 512

    static func rule(for proposal: RuleProposal, userID: UInt32) throws -> Rule {
        guard proposal.action != .ask else { throw ServiceError.invalidConfiguration("A suggested rule allows or denies") }
        var rule = Rule(
            id: Rule.proposalIDPrefix + UUID().uuidString.lowercased(), action: proposal.action, destination: try destination(of: proposal))
        rule.enabled = false
        rule.userID = userID
        rule.direction = .outgoing
        rule.transport = proposal.transport
        rule.ports = proposal.port.map { [PortRange($0)] }
        rule.process = try proposal.process.map(pattern)
        return rule
    }

    /// The suggestion that waits already and says the same, whatever its ID.
    static func waiting(like rule: Rule, in waiting: [Rule]) throws -> Rule? {
        func content(_ rule: Rule) throws -> Data {
            var rule = rule
            rule.id = ""
            return try WireCoding.encoder.encode(rule)
        }
        let wanted = try content(rule)
        return try waiting.first { try content($0) == wanted }
    }

    private static func destination(of proposal: RuleProposal) throws -> Destination {
        switch (proposal.host, proposal.address) {
        case (let host?, nil):
            guard host.utf8.count <= 254, let name = HostnameNormalizer.aceName(host, trailingDot: .stripOne) else {
                throw ServiceError.invalidConfiguration("Not a host name")
            }
            return Destination(proposal.includeSubdomains == true ? .domain : .host, name)
        case (nil, let address?):
            guard address.utf8.count <= 64, PolicyValidator.isValid(Destination(.ip, address)) else {
                throw ServiceError.invalidConfiguration("Not an IP address")
            }
            return Destination(.ip, address)
        default: throw ServiceError.invalidConfiguration("A suggested rule names one server, by name or by address")
        }
    }

    /// The program by its path, and by its signature as well when the caller names one. The path always stays: the identifiers are the
    /// caller's claim, and with the path a false claim makes a rule that matches nothing instead of one that names another program.
    private static func pattern(of process: ProcessIdentity) throws -> IdentityPattern {
        let identifiers = [process.codeIdentifier, process.teamIdentifier].compactMap { $0 }
        guard process.path.hasPrefix("/"), process.path.utf8.count <= maximumPathBytes,
            identifiers.allSatisfy({ $0.utf8.count <= maximumIdentifierBytes }), ([process.path] + identifiers).allSatisfy(isPlain)
        else { throw ServiceError.invalidConfiguration("Not a program") }
        return IdentityPattern(
            path: process.path, codeIdentifier: process.codeIdentifier, teamIdentifier: process.teamIdentifier,
            requireTrustedSignature: process.teamIdentifier == nil ? nil : true)
    }
    /// No line breaks and no invisible characters that reorder what the owner reads.
    private static func isPlain(_ text: String) -> Bool { text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil }
}
