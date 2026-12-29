import PolicyCore
import Testing

@Suite struct ScriptingToolsTests {
    @Test(arguments: [
        ("com.apple.perl", "/usr/bin/perl"), ("com.apple.perl5", "/usr/bin/perl5.34"), ("com.apple.python3", "/x/Python.app/Contents/MacOS/Python"),
        ("com.apple.curl", "/tmp/Photos"), (nil, "/usr/bin/python3.9"), ("com.apple.zsh", "/bin/zsh"), ("com.apple.osascript", "/usr/bin/osascript")
    ])
    func toolsThatRunAScriptAreFoundByEitherName(identifier: String?, path: String) {
        #expect(ProcessIdentity(path: path, codeIdentifier: identifier).isScriptingTool)
    }

    @Test(arguments: [
        ("com.apple.Safari", "/Applications/Safari.app/Contents/MacOS/Safari"), ("com.apple.Terminal", "/System/Applications/Terminal.app"),
        ("com.apple.mDNSResponder", "/usr/sbin/mDNSResponder"), ("com.apple.sharingd", "/usr/libexec/sharingd"), (nil, "/usr/libexec/nsurlsessiond"), (nil, "")
    ])
    func ordinaryApplePrograms(identifier: String?, path: String) {
        #expect(!ProcessIdentity(path: path, codeIdentifier: identifier).isScriptingTool)
    }
}
