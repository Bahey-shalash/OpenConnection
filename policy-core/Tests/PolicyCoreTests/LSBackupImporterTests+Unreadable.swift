import Testing

@testable import PolicyCore

/// Rules of a backup with a value of the wrong type.
extension LSBackupImporterTests {
    /// Read without it, a rule for one program or one person would hold for all of them.
    @Test(
        "a rule whose limit cannot be read is left out",
        arguments: [
            #""process": ["/usr/bin/curl"]"#, #""via": 5"#, #""uid": "me""#, #""profile": {"id": "p"}"#, #""group": 1"#, #""disabled": "true""#,
            #""approved": 0"#, #""requiresTrustedSignatureForAnyProcess": 1"#, #""direction": ["incoming"]"#, #""x-openconnection-baseline": "yes""#
        ])
    func aRuleWhoseLimitCannotBeReadIsLeftOut(field: String) throws {
        let limit = field.replacing("x-openconnection-baseline", with: LSBackupKeys.cloneRuleBaseline)
        let text = """
            {"bundleVersion": 8015, "groups": {"g": {"isActive": false}}, "profiles": {"p": {"name": "P"}}, "rules": [
              {"action": "allow", "owner": 1, "remote": "any", \(limit)}, {"action": "deny", "owner": 1, "remote": "any"}
            ]}
            """
        let result = try LSBackup.import(LSBackupFixture.data(text), options: LSBackupImportOptions(now: LSBackupFixture.now))
        #expect(result.configuration.policy.rules.map(\.action) == [.deny])
        #expect(result.report.omittedRuleCount == 1)
        #expect(result.report.findings.contains { $0.ruleSkipped && $0.path == "rules[0]" })
    }

    @Test("a rule with something unreadable that does not limit it is kept")
    func aRuleWithSomethingUnreadableThatDoesNotLimitItIsKept() throws {
        let text = """
            {"bundleVersion": 8015, "rules": [{"action": "deny", "owner": 1, "remote": "any", "notes": 5, "customName": 1, "lastUsed": "x", "hidden": 1}]}
            """
        let result = try LSBackup.import(LSBackupFixture.data(text), options: LSBackupImportOptions(now: LSBackupFixture.now))
        #expect(result.configuration.policy.rules.count == 1)
    }
}
