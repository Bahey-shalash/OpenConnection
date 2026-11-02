import Foundation
import Testing

/// Pins where the signing team enters the product (invariants.md D54): the placeholders the generator writes, the one team the installer
/// hard-codes, and no team literal in the Swift sources of the packages.
struct TeamIdentifierTests {
    private let teamPattern = "^[A-Z0-9]{10}$"

    /// Pins invariants.md D54: the installer hard-codes exactly one team, as one ten-character `TEAM=` assignment, and checks the daemon's
    /// signature against it.
    @Test("the installer hard-codes exactly one ten-character team and checks the daemon against it")
    func installerHardCodesOneTeam() throws {
        let installer = try DeploymentFiles.deploymentText("install-local.sh")
        let assignments = DeploymentFiles.captures(#"(?m)^TEAM=(\S+)$"#, in: installer)
        #expect(assignments.count == 1, "\(assignments)")
        #expect(assignments.first?.range(of: teamPattern, options: .regularExpression) != nil)
        #expect(installer.contains("grep -q \"TeamIdentifier=$TEAM\""))
    }

    /// Pins invariants.md D54: the generator's `--team` must be a ten-character `0-9A-Z` team, and the placeholder it writes when no team is
    /// given is `XXXXXXXXXX`. The OpenConnection signing-team build setting is the team variable.
    @Test("the generator validates the team format and writes the placeholder when no team is given")
    func generatorValidatesTheTeamFormat() throws {
        let generator = try DeploymentFiles.deploymentText("generate.py")
        #expect(generator.contains("if arguments.team and not re.fullmatch(TEAM_PATTERN, arguments.team):"))
        #expect(generator.contains("'OPENCONNECTION_TEAM_ID'") || generator.contains("$(OPENCONNECTION_TEAM_ID)"))
        #expect(generator.contains("PLACEHOLDER_TEAM = IDENTITIES['team']['placeholder']"))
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
