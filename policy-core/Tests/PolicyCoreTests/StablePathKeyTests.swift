import Foundation
import XCTest
@testable import PolicyCore

/// Spec row 13, build 8015: the ordered path-key table (private research notes).
final class StablePathKeyTests: XCTestCase {
    private func key(_ path: String) -> String { StablePathKey.key(forPath: path) }

    func testTableHasTheFivePrecedenceEntriesThatCompile() throws {
        XCTAssertEqual(StablePathKey.table.count, 5)
        for entry in StablePathKey.table { XCTAssertNoThrow(try NSRegularExpression(pattern: entry.pattern)) }
    }

    func testTemporaryBundleKeepsBundleAndInnerPath() {
        XCTAssertEqual(key("/private/tmp/AppTranslocation/3F2A/d/Foo.app/Contents/MacOS/Foo"), "path.private/tmp/*/Foo.app/Contents/MacOS/Foo")
        XCTAssertEqual(key("/private/var/folders/xy/abc123/T/Bar.xpc/Contents/MacOS/Bar"), "path.private/var/folders/*/Bar.xpc/Contents/MacOS/Bar")
        // Lazy directory skipping: the first bundle component wins over a nested one.
        XCTAssertEqual(
            key("/private/tmp/x/Outer.app/Contents/Frameworks/Inner.framework/Contents/MacOS/Inner"),
            "path.private/tmp/*/Outer.app/Contents/Frameworks/Inner.framework/Contents/MacOS/Inner")
    }

    func testTemporaryPlainFileKeepsOnlyItsName() {
        XCTAssertEqual(key("/private/tmp/build-42/tool"), "path.private/tmp/*/tool")
        XCTAssertEqual(key("/private/tmp/tool"), "path.private/tmp/*/tool")
        XCTAssertEqual(key("/private/var/folders/xy/abc/T/helper"), "path.private/var/folders/*/helper")
        // A bundle without Contents/ falls through to the plain-file entry.
        XCTAssertEqual(key("/private/tmp/x/Foo.app"), "path.private/tmp/*/Foo.app")
    }

    func testHomebrewVersionDirectoriesAreWildcarded() {
        XCTAssertEqual(key("/opt/homebrew/Cellar/wget/1.24.5/bin/wget"), "path.opt/homebrew/Cellar/wget/*/bin/wget")
        XCTAssertEqual(
            key("/usr/local/Caskroom/firefox/128.0/Firefox.app/Contents/MacOS/firefox"), "path.usr/local/Caskroom/firefox/*/Firefox.app/Contents/MacOS/firefox")
        XCTAssertEqual(key("/Users/sam/homebrew/Cellar/jq/1.7/bin/jq"), "path.Users/sam/homebrew/Cellar/jq/*/bin/jq")
        XCTAssertEqual(key("/Users/sam/.brew/Cellar/jq/1.7/bin/jq"), "path.Users/sam/.brew/Cellar/jq/*/bin/jq")
        XCTAssertEqual(
            key("/Users/sam/.linuxbrew/Cellar/jq/1.7/bin/jq"), "/Users/sam/.linuxbrew/Cellar/jq/1.7/bin/jq",
            "the vendor table only knows brew/homebrew prefixes")
        // Tools that Homebrew carries itself.
        XCTAssertEqual(
            key("/opt/homebrew/Library/Homebrew/vendor/portable-ruby/3.3.4/bin/ruby"), "path.opt/homebrew/Library/Homebrew/vendor/portable-ruby/*/bin/ruby")
        XCTAssertEqual(key("/opt/homebrew/bin/wget"), "/opt/homebrew/bin/wget", "symlinked bin paths are not versioned")
    }

    func testNixStoreWithAndWithoutVersion() {
        let hash = "0123456789abcdfghijklmnpqrsvwxyz"  // the Nix base-32 alphabet (no e, o, t, u)
        XCTAssertEqual(key("/nix/store/\(hash)-curl-8.9.1/bin/curl"), "path.nix/store/*-curl-*/bin/curl")
        XCTAssertEqual(key("/nix/store/\(hash)-python3-3.12.4-env/bin/python3"), "path.nix/store/*-python3-*/bin/python3")
        XCTAssertEqual(key("/nix/store/\(hash)-hello/bin/hello"), "path.nix/store/*-hello/bin/hello")
        XCTAssertEqual(
            key("/nix/store/0123456789abcdeghijklmnpqrsvwxyz-curl-8.9.1/bin/curl"), "/nix/store/0123456789abcdeghijklmnpqrsvwxyz-curl-8.9.1/bin/curl",
            "e is outside the Nix alphabet")
    }

    func testOrdinaryPathsAreUnchanged() {
        for path in ["/Applications/Safari.app/Contents/MacOS/Safari", "/usr/bin/curl", "/tmp/tool", "/private/tmpfoo/tool"] {
            XCTAssertEqual(key(path), path)
        }
    }

    func testValidityAcceptsCanonicalKeys() {
        XCTAssertTrue(ExecutableIdentifyingProperty.valid("path.private/tmp/*/tool"))
        XCTAssertFalse(ExecutableIdentifyingProperty.valid("path."))
        XCTAssertFalse(ExecutableIdentifyingProperty.valid("path.private/tmp/"))
        var pattern = IdentityPattern()
        pattern.identifyingProperty = "path.private/tmp/*/tool"
        XCTAssertEqual(ExecutableIdentifyingProperty.rank(pattern), 1)
    }

    func testRulesMatchTranslocatedAppsByCanonicalOrRawPath() throws {
        func rule(_ id: String, _ property: String) -> Rule {
            var r = Rule(id: id, action: .allow)
            r.process = IdentityPattern()
            r.process?.identifyingProperty = property
            return r
        }
        func flow(_ path: String) -> Flow {
            Flow(
                id: "f", process: ProcessIdentity(path: path), userID: 501, direction: .outgoing, transport: .tcp,
                remoteAddress: "203.0.113.5", remotePort: 443, verifiedHostnames: ["api.example.com"], timestamp: Date(timeIntervalSince1970: 100))
        }
        let first = "/private/tmp/AppTranslocation/AAAA/d/Foo.app/Contents/MacOS/Foo"
        let moved = "/private/tmp/AppTranslocation/BBBB/d/Foo.app/Contents/MacOS/Foo"
        var engine = try PolicyEngine(policy: Policy(rules: [rule("canonical", "path.private/tmp/*/Foo.app/Contents/MacOS/Foo")]))
        XCTAssertEqual(engine.evaluate(flow(moved)).ruleID, "canonical")
        engine = try PolicyEngine(policy: Policy(rules: [rule("raw", first)]))
        XCTAssertEqual(engine.evaluate(flow(moved)).ruleID, "raw", "a raw rule path is canonicalised the same way")
        XCTAssertEqual(engine.evaluate(flow("/private/tmp/x/Other.app/Contents/MacOS/Other")).action, .ask)
        engine = try PolicyEngine(policy: Policy(rules: [rule("plain", "/Applications/Foo.app/Contents/MacOS/Foo")]))
        XCTAssertEqual(engine.evaluate(flow("/Applications/Foo.app/Contents/MacOS/Foo")).ruleID, "plain")
    }

    func testCanonicalKeysAreNotExportedToLSRules() {
        XCTAssertNotNil(LSRulesSyntax.processProblem("path.private/tmp/*/tool"), ".lsrules has no syntax for canonical keys")
    }
}
