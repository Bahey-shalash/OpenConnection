import Foundation
import Testing
@testable import PolicyCore

/// Spec row 13, build 8015: the ordered path-key table (private research notes).
struct StablePathKeyTests {
    @Test("the table has the five recovered entries and each compiles")
    func tableHasTheFivePrecedenceEntriesAndEachCompiles() {
        #expect(StablePathKey.table.count == 5)
        for entry in StablePathKey.table { #expect(throws: Never.self) { try NSRegularExpression(pattern: entry.pattern) } }
    }

    @Test(
        "a temporary bundle keeps the bundle and its inner path",
        arguments: [
            ("/private/tmp/AppTranslocation/3F2A/d/Foo.app/Contents/MacOS/Foo", "path.private/tmp/*/Foo.app/Contents/MacOS/Foo"),
            ("/private/var/folders/xy/abc123/T/Bar.xpc/Contents/MacOS/Bar", "path.private/var/folders/*/Bar.xpc/Contents/MacOS/Bar"),
            // Lazy directory skipping: the first bundle component wins over a nested one.
            (
                "/private/tmp/x/Outer.app/Contents/Frameworks/Inner.framework/Contents/MacOS/Inner",
                "path.private/tmp/*/Outer.app/Contents/Frameworks/Inner.framework/Contents/MacOS/Inner"
            )
        ])
    func temporaryBundleKeepsTheBundleAndItsInnerPath(path: String, key: String) {
        #expect(StablePathKey.key(forPath: path) == key)
    }

    @Test(
        "a temporary plain file keeps only its name",
        arguments: [
            ("/private/tmp/build-42/tool", "path.private/tmp/*/tool"), ("/private/tmp/tool", "path.private/tmp/*/tool"),
            ("/private/var/folders/xy/abc/T/helper", "path.private/var/folders/*/helper"),
            // A bundle without Contents/ falls through to the plain-file entry.
            ("/private/tmp/x/Foo.app", "path.private/tmp/*/Foo.app")
        ])
    func temporaryPlainFileKeepsOnlyItsName(path: String, key: String) {
        #expect(StablePathKey.key(forPath: path) == key)
    }

    @Test(
        "Homebrew version directories are wildcarded",
        arguments: [
            ("/opt/homebrew/Cellar/wget/1.24.5/bin/wget", "path.opt/homebrew/Cellar/wget/*/bin/wget"),
            (
                "/usr/local/Caskroom/firefox/128.0/Firefox.app/Contents/MacOS/firefox",
                "path.usr/local/Caskroom/firefox/*/Firefox.app/Contents/MacOS/firefox"
            ),
            ("/Users/sam/homebrew/Cellar/jq/1.7/bin/jq", "path.Users/sam/homebrew/Cellar/jq/*/bin/jq"),
            ("/Users/sam/.brew/Cellar/jq/1.7/bin/jq", "path.Users/sam/.brew/Cellar/jq/*/bin/jq"),
            // Tools that Homebrew carries itself.
            (
                "/opt/homebrew/Library/Homebrew/vendor/portable-ruby/3.3.4/bin/ruby",
                "path.opt/homebrew/Library/Homebrew/vendor/portable-ruby/*/bin/ruby"
            )
        ])
    func homebrewVersionDirectoriesAreWildcarded(path: String, key: String) {
        #expect(StablePathKey.key(forPath: path) == key)
    }

    @Test("the vendor table only knows brew and homebrew prefixes")
    func vendorTableOnlyKnowsBrewAndHomebrewPrefixes() {
        let linuxbrew = "/Users/sam/.linuxbrew/Cellar/jq/1.7/bin/jq"
        #expect(StablePathKey.key(forPath: linuxbrew) == linuxbrew)
    }

    @Test("a symlinked bin path is not versioned")
    func symlinkedBinPathIsNotVersioned() {
        #expect(StablePathKey.key(forPath: "/opt/homebrew/bin/wget") == "/opt/homebrew/bin/wget")
    }

    /// The Nix base-32 alphabet has no e, o, t or u.
    private static let nixHash = "0123456789abcdfghijklmnpqrsvwxyz"

    @Test(
        "a Nix store path keeps its name and drops hash and version",
        arguments: [
            ("/nix/store/\(StablePathKeyTests.nixHash)-curl-8.9.1/bin/curl", "path.nix/store/*-curl-*/bin/curl"),
            ("/nix/store/\(StablePathKeyTests.nixHash)-python3-3.12.4-env/bin/python3", "path.nix/store/*-python3-*/bin/python3"),
            ("/nix/store/\(StablePathKeyTests.nixHash)-hello/bin/hello", "path.nix/store/*-hello/bin/hello")
        ])
    func nixStorePathKeepsItsNameAndDropsHashAndVersion(path: String, key: String) {
        #expect(StablePathKey.key(forPath: path) == key)
    }

    @Test("a Nix store hash with an e is outside the alphabet and stays as it is")
    func nixStoreHashWithAnEIsOutsideTheAlphabetAndStaysAsItIs() {
        let path = "/nix/store/0123456789abcdeghijklmnpqrsvwxyz-curl-8.9.1/bin/curl"
        #expect(StablePathKey.key(forPath: path) == path)
    }

    @Test(
        "an ordinary path is unchanged",
        arguments: ["/Applications/Safari.app/Contents/MacOS/Safari", "/usr/bin/curl", "/tmp/tool", "/private/tmpfoo/tool"])
    func ordinaryPathIsUnchanged(path: String) {
        #expect(StablePathKey.key(forPath: path) == path)
    }

    @Test("canonical keys are not exported to LS rules")
    func canonicalKeysAreNotExportedToLSRules() {
        #expect(LSRulesSyntax.processProblem("path.private/tmp/*/tool") != nil, ".lsrules has no syntax for canonical keys")
    }
}
