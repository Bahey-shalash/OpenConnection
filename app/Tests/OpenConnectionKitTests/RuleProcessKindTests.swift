import PolicyCore
import Testing

@testable import OpenConnectionKit

/// What kind of program a rule names, from its path.
struct RuleProcessKindTests {
    private func rule(_ id: String, path: String? = nil) -> Rule { RuleListQueryFakes.rule(id, path: path) }

    @Test("a rule without a program has no kind")
    func ruleWithoutAProgramHasNoKind() {
        #expect(RuleProcessKind.of(rule("a")) == nil)
    }

    @Test("a program under a system folder is a macOS program", arguments: ["/System/Library/x", "/usr/bin/x", "/sbin/x", "/bin/x"])
    func programUnderASystemFolderIsAMacOSProgram(path: String) {
        #expect(RuleProcessKind.of(rule("a", path: path)) == .macOS, "\(path)")
    }

    @Test("an application bundle is an application and any other program is a background program")
    func applicationBundleIsAnApplicationAndAnyOtherProgramIsABackgroundProgram() {
        #expect(RuleProcessKind.of(rule("a", path: "/Applications/A.app/Contents/MacOS/A")) == .application)
        #expect(RuleProcessKind.of(rule("a", path: "/opt/tool")) == .background)
    }
}
