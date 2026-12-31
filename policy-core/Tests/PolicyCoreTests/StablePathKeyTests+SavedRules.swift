import Foundation
import Testing
@testable import PolicyCore

/// Rules keep the text of a key or a path. These pin the keys, so a rule saved by one version still fits the same programs in the next.
extension StablePathKeyTests {
    private static let hash = "0123456789abcdfghijklmnpqrsvwxyz"

    /// Real places of programs, with the key each one always had. nil: the path is its own key.
    private static let places: [(path: String, key: String?)] = [
        ("/Applications/Safari.app/Contents/MacOS/Safari", nil),
        ("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator", nil),
        ("/Applications/Firefox.app/Contents/MacOS/updater.app/Contents/MacOS/org.mozilla.updater", nil),
        ("/System/Applications/Mail.app/Contents/MacOS/Mail", nil),
        ("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", nil),
        ("/Users/sam/Applications/Tool.app/Contents/MacOS/Tool", nil),
        ("/Library/PrivilegedHelperTools/com.example.helper", nil),
        ("/usr/libexec/nsurlsessiond", nil),
        ("/usr/bin/curl", nil),
        ("/usr/local/bin/node", nil),
        ("/opt/homebrew/opt/python@3.13/bin/python3", nil),
        ("/opt/homebrew/Cellar/wget/1.25.0_1/bin/wget", "path.opt/homebrew/Cellar/wget/*/bin/wget"),
        (
            "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python",
            "path.opt/homebrew/Cellar/python@3.13/*/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        ),
        ("/usr/local/Cellar/git/2.47.1/libexec/git-core/git-remote-http", "path.usr/local/Cellar/git/*/libexec/git-core/git-remote-http"),
        (
            "/opt/homebrew/Caskroom/firefox/133.0/Firefox.app/Contents/MacOS/firefox",
            "path.opt/homebrew/Caskroom/firefox/*/Firefox.app/Contents/MacOS/firefox"
        ),
        ("/Users/sam/Cellar/jq/1.7/bin/jq", "path.Users/sam/Cellar/jq/*/bin/jq"),
        ("/nix/store/\(hash)-nodejs-22.11.0/bin/node", "path.nix/store/*-nodejs-*/bin/node"),
        ("/nix/store/\(hash)-git-remote-hg-1.0/bin/git-remote-hg", "path.nix/store/*-git-remote-hg-*/bin/git-remote-hg"),
        ("/nix/var/nix/profiles/default/bin/nix", nil),
        ("/private/var/folders/ab/cd12/X/com.example/Update.app/Contents/Helpers/tool", "path.private/var/folders/*/Update.app/Contents/Helpers/tool"),
        ("/private/var/db/tool", nil)
    ]

    @Test("real programs keep the key they always had", arguments: places)
    func realProgramsKeepTheKeyTheyAlwaysHad(path: String, key: String?) {
        #expect(StablePathKey.key(forPath: path) == key ?? path)
    }

    @Test(
        "odd paths stay predictable",
        arguments: [
            // A Nix name without a first word has no version.
            ("/nix/store/\(hash)--1/bin/x", "path.nix/store/*--1/bin/x"),
            ("/nix/store/\(hash)---1/bin/x", "path.nix/store/*---*/bin/x"),
            ("/nix/store/\(hash)-1/bin/x", "path.nix/store/*-1/bin/x"),
            ("/nix/store/\(hash)-a-/bin/x", "path.nix/store/*-a-/bin/x"),
            // A folder, not a program: rules cannot name one either.
            ("/opt/homebrew/Cellar/wget/1.0/bin/", "/opt/homebrew/Cellar/wget/1.0/bin/"),
            ("/private/tmp/A.app/Contents/", "/private/tmp/A.app/Contents/"),
            ("/opt/homebrew/Cellar/wget/1.25.0", "/opt/homebrew/Cellar/wget/1.25.0"),
            ("/opt/homebrew/Cellar/wget//bin", "/opt/homebrew/Cellar/wget//bin"),
            ("relative/tool", "relative/tool"), ("/", "/"), ("", "")
        ])
    func oddPathsStayPredictable(path: String, key: String) {
        #expect(StablePathKey.key(forPath: path) == key)
    }

    @Test("a saved rule fits the same program, by its key and by its path", arguments: places)
    func savedRuleFitsTheSameProgram(path: String, key: String?) throws {
        let flow = Flow(
            id: "f", process: ProcessIdentity(path: path), userID: 501, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.5",
            remotePort: 443, verifiedHostnames: ["api.example.com"], timestamp: Date(timeIntervalSince1970: 100))
        for saved in [key ?? path, path] {
            let json = #"{"rules": [{"id": "saved", "action": "deny", "process": {"identifyingProperty": "\#(saved)"}}]}"#
            let policy = try JSONDecoder().decode(Policy.self, from: Data(json.utf8))
            var engine = try PolicyEngine(policy: policy)
            #expect(engine.evaluate(flow).ruleID == "saved")
        }
    }
}
