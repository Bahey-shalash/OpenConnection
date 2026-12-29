import Foundation
import Testing

/// Pins where the signing team enters the product (invariants.md D54): through `--team` only, with no team literal in a
/// script or in the Swift sources of the packages.
struct TeamIdentifierTests {
    private let teamPattern = "^[A-Z0-9]{10}$"

    /// Pins invariants.md D54: no script names a team of its own. The service trusts the team that signed it.
    @Test("no script hard-codes a team", arguments: ["uninstall-local.sh", "generate.py", "build.py", "verify.py", "release.py"])
    func noScriptHardCodesATeam(script: String) throws {
        let text = try DeploymentFiles.deploymentText(script)
        #expect(DeploymentFiles.captures(#"(?m)(?:^TEAM=|["'])([A-Z0-9]{10})(?:$|["'])"#, in: text) == [])
    }

    /// Pins invariants.md D54: the generator's `--team` must be a ten-character `0-9A-Z` team, and the placeholder for none is
    /// `XXXXXXXXXX`. The OpenConnection signing-team build setting is the team variable.
    @Test("the generator validates the team format")
    func generatorValidatesTheTeamFormat() throws {
        let generator = try DeploymentFiles.deploymentText("generate.py")
        #expect(generator.contains("if arguments.team and not re.fullmatch(TEAM_PATTERN, arguments.team):"))
        #expect(generator.contains("'OPENCONNECTION_TEAM_ID'") || generator.contains("$(OPENCONNECTION_TEAM_ID)"))
        let team = try #require(DeploymentFiles.json("identities.json")["team"] as? [String: String])
        #expect(team["placeholder"] == "XXXXXXXXXX")
        #expect(team["pattern"] == "[A-Z0-9]{10}")
    }

    /// Pins invariants.md D54: no Swift source of a package (outside tests and build folders) contains a quoted team-ID-shaped literal, so no
    /// signer is hard-coded in code. Generated project files are outside this gate; they carry the team of the last `--team` run.
    @Test("no Swift source of a package hard-codes a team")
    func noSwiftSourceHardCodesATeam() throws {
        let packages = [
            "app", "policy-service", "filter-platform", "endpoint-security", "daemon-host", "cli", "app-updater", "policy-core",
            "traffic-stats", "process-identity", "geo-lookup", "dns-resolver", "subscription-updater", "deployment/Sources"
        ]
        let quoted = try NSRegularExpression(pattern: #""[A-Z0-9]{10}""#)
        var offenders: [String] = []
        for package in packages {
            let root = DeploymentFiles.repositoryRoot.appendingPathComponent(package)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let parts = url.path.components(separatedBy: "/")
                if parts.contains(where: { $0 == "Tests" || $0.hasPrefix(".") || $0 == "build" }) { continue }
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                if quoted.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                    offenders.append(url.path)
                }
            }
        }
        #expect(offenders == [])
    }
}
