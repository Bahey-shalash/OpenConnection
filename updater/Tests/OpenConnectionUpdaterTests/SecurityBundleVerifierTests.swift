import Testing

@testable import OpenConnectionUpdater

/// DIP-UPD-04: the anchored signer requirement is built only from a well-formed Team ID. The real checks are in
/// `SecurityBundleVerifierIntegrationTests`.
struct SecurityBundleVerifierTests {
    @Test("the signer requirement is built from a well-formed Team ID")
    func signerRequirementIsBuiltFromAWellFormedTeamID() {
        #expect(
            SecurityBundleVerifier.signerRequirement(team: "MLZF7K7B5R") == "anchor apple generic and certificate leaf[subject.OU] = \"MLZF7K7B5R\"")
    }

    @Test("no requirement is built from anything else", arguments: ["", "AAAA", "mlzf7k7b5r", "MLZF7K7B5R\" or anchor apple", "MLZF7K7B5R1"])
    func noRequirementFromAMalformedTeamID(team: String) {
        #expect(SecurityBundleVerifier.signerRequirement(team: team) == nil, "\(team)")
    }
}
