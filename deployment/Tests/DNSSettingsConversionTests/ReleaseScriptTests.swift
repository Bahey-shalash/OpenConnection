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

    @Test("a Developer ID signature carries the distribution forms of the network extension values")
    func aDeveloperIDSignatureRenamesTheNetworkExtensionValues() throws {
        let script = """
            import verify
            verify.read_config_entitlements = lambda name: {verify.NETWORK_EXTENSION_ENTITLEMENT: ['dns-proxy']}
            for value in ('dns-proxy-systemextension', 'dns-proxy'):
                for distribution in (True, False):
                    try:
                        verify.check_embedded_entitlements('app', {verify.NETWORK_EXTENSION_ENTITLEMENT: [value]}, 'ABCDE12345', distribution)
                        print('yes', end=' ')
                    except verify.VerificationFailed:
                        print('no', end=' ')
            """
        #expect(try DeploymentFiles.python(script) == "yes no no yes")
    }

    /// What `verify.py` says about an app with these bytes and this line of its signature, or "accepted".
    private func developerSwitches(_ app: String, _ signature: String) throws -> String {
        try DeploymentFiles.python(
            """
            import verify
            try:
                verify.check_developer_switches(\(app), '\(signature)')
                print('accepted')
            except verify.VerificationFailed as failure:
                print(failure)
            """)
    }

    @Test("an app signed for distribution is refused when it has the developer switches")
    func aReleaseHasNoDeveloperSwitches() throws {
        let with = "b'..' + verify.DEVELOPMENT_MARKER.encode() + b'..'"
        let without = "b'OPENCONNECTION_DEMO'"
        let distribution = "Authority=Developer ID Application: Someone (ABCDE12345)"
        let development = "Authority=Apple Development: Someone (ABCDE12345)"
        #expect(try developerSwitches(without, distribution) == "accepted", "the names of the switches are in every build")
        #expect(try developerSwitches(with, distribution).contains("has the developer switches"))
        #expect(try developerSwitches(with, development) == "accepted")
        #expect(try developerSwitches(without, development).contains("could not find it"), "a marker that no build contains would pass every release")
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
            "['--output', 'x']", "['--output', 'x', '--rehearse']", "['--output', 'x', '--xcode']",
            "['--output', 'x', '--xcode', '--team', 'ABCDE12345', '--derived-data', 'd', '--identity', 'i']",
            "['--output', 'x', '--rehearse', '--app', 'a', '--update-key', 'k']",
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
