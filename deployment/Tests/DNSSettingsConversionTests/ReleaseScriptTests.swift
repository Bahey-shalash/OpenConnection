import Foundation
import Testing

/// The parts of the release path that need no certificate: what `verify.py` accepts in a signature, and what `release.py` reads and refuses.
struct ReleaseScriptTests {
    /// Whether `verify.py` accepts these entitlements in the app's signature. `Config/` is replaced by one app entitlement.
    private func accepts(_ embedded: String, distribution: Bool) throws -> Bool {
        let answer = try DeploymentFiles.python(
            """
            import verify
            verify.read_config_entitlements = lambda name: {'group': ['$(TeamIdentifierPrefix)local'], 'app-sandbox': False}
            try:
                verify.check_embedded_entitlements('app', \(embedded), 'ABCDE12345', \(distribution ? "True" : "False"))
                print('accepted')
            except verify.VerificationFailed:
                print('refused')
            """)
        return answer == "accepted"
    }

    @Test("a signature must carry the entitlements asked for, and no others")
    func aSignatureMustCarryTheEntitlementsAskedFor() throws {
        let asked = "{'group': ['ABCDE12345.local'], 'com.apple.application-identifier': 'x'}"
        #expect(try accepts(asked, distribution: true))
        #expect(try !accepts("{}", distribution: true), "the entitlement is missing")
        #expect(try !accepts("{'group': ['OTHERTEAM1.local']}", distribution: true), "another team's group")
        #expect(try !accepts("{'group': ['ABCDE12345.local'], 'com.apple.security.cs.disable-library-validation': True}", distribution: true))
    }

    @Test("a debugger may attach to a development build and never to a release")
    func aReleaseLetsNoDebuggerAttach() throws {
        let debuggable = "{'group': ['ABCDE12345.local'], 'com.apple.security.get-task-allow': True}"
        #expect(try accepts(debuggable, distribution: false))
        #expect(try !accepts(debuggable, distribution: true))
    }

    /// The script reads the key out of the Swift source, so a change of that line must fail here and not on the day of a release.
    @Test("the release script finds the update key the app has built in")
    func theReleaseScriptFindsTheBuiltInUpdateKey() throws {
        let script = "import release; print('found ' + release.pinned_update_key(release.UPDATES_SOURCE.read_text()))"
        #expect(try DeploymentFiles.python(script).hasPrefix("found"))
        let filled = #"static let builtIn = UpdateEndpoint(feedURL: "https://a.example/f", publicKeyBase64: "S2V5", allowedHosts: [])"#
        #expect(try DeploymentFiles.python("import release; print(release.pinned_update_key('\(filled)'))") == "S2V5")
    }

    @Test(
        "the release script refuses a half-given feed, an insecure address and a missing certificate",
        arguments: [
            "['--output', 'x']", "['--output', 'x', '--rehearse']", "['--output', 'x', '--rehearse', '--app', 'a', '--update-key', 'k']",
            "['--output', 'x', '--rehearse', '--app', 'a', '--update-key', 'k', '--download-base', 'http://a', '--release-notes', 'https://a']"
        ])
    func theReleaseScriptRefuses(arguments: String) throws {
        let answer = try DeploymentFiles.python(
            """
            import release
            sys.stderr = open('/dev/null', 'w')
            try:
                release.parse_arguments(\(arguments))
                print('accepted')
            except SystemExit:
                print('refused')
            """)
        #expect(answer == "refused")
    }
}
