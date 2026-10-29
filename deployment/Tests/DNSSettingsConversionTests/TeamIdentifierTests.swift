import Foundation
import XCTest

/// Pins where the signing team enters the product (invariants.md D54): the placeholders the generator writes, the one team the installer
/// hard-codes, and no team literal in the Swift sources of the packages.
final class TeamIdentifierTests: XCTestCase {
    private let teamPattern = "^[A-Z0-9]{10}$"

    /// Pins invariants.md D54: the installer hard-codes exactly one team, as one ten-character `TEAM=` assignment, and checks the daemon's
    /// signature against it.
    func testInstallerHardCodesOneTeam() throws {
        let installer = String(decoding: try GoldenFile.deployment("install-local.sh"), as: UTF8.self)
        let assignments = GoldenFile.captures(#"(?m)^TEAM=(\S+)$"#, in: installer)
        XCTAssertEqual(assignments.count, 1, "\(assignments)")
        XCTAssertNotNil(assignments.first?.range(of: teamPattern, options: .regularExpression))
        XCTAssertTrue(installer.contains("grep -q \"TeamIdentifier=$TEAM\""))
    }

    /// Pins invariants.md D54: the generator's `--team` must be a ten-character `0-9A-Z` team, and the placeholder it writes when no team is
    /// given is `XXXXXXXXXX`. The OpenConnection signing-team build setting is the team variable.
    func testGeneratorValidatesTheTeamFormat() throws {
        let generator = String(decoding: try GoldenFile.deployment("generate.py"), as: UTF8.self)
        XCTAssertTrue(generator.contains("if arguments.team and not re.fullmatch(TEAM_PATTERN, arguments.team):"))
        XCTAssertTrue(generator.contains("'OPENCONNECTION_TEAM_ID'") || generator.contains("$(OPENCONNECTION_TEAM_ID)"))
        XCTAssertTrue(generator.contains("PLACEHOLDER_TEAM = IDENTITIES['team']['placeholder']"))
        let team = try XCTUnwrap(GoldenFile.json("identities.json")["team"] as? [String: String])
        XCTAssertEqual(team["placeholder"], "XXXXXXXXXX")
        XCTAssertEqual(team["pattern"], "[A-Z0-9]{10}")
    }

    /// Pins invariants.md D54: no Swift source of a package (outside tests and build folders) contains a quoted team-ID-shaped literal, so no
    /// signer is hard-coded in code. Generated project files are outside this gate; they carry the team of the last `--team` run.
    func testNoSwiftSourceHardCodesATeam() throws {
        let packages = [
            "app", "service", "platform", "platform-es", "daemon", "cli", "updater", "clone", "monitor", "identity", "geo",
            "resolver", "subscriptions", "deployment/Sources"
        ]
        let quoted = try NSRegularExpression(pattern: #""[A-Z0-9]{10}""#)
        var offenders: [String] = []
        for package in packages {
            let root = GoldenFile.repositoryRoot.appendingPathComponent(package)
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
        XCTAssertEqual(offenders, [])
    }
}
