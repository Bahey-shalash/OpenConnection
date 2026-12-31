import PolicyCore
import Testing

@Suite struct ScriptingToolsTests {
    @Test(arguments: [
        ("com.apple.perl", "/usr/bin/perl"), ("com.apple.perl5", "/usr/bin/perl5.34"), ("com.apple.python3", "/x/Python.app/Contents/MacOS/Python"),
        ("com.apple.curl", "/tmp/Photos"), (nil, "/usr/bin/python3.9"), ("com.apple.zsh", "/bin/zsh"), ("com.apple.osascript", "/usr/bin/osascript"),
        // `swift file.swift` runs the script in the frontend, and `git push` sends in a program of its own.
        ("com.apple.swift-frontend", "/usr/bin/swift-frontend"), ("com.apple.git-remote-http", "/usr/libexec/git-core/git-remote-http"),
        ("com.apple.nscurl", "/usr/bin/nscurl")
    ])
    func toolsThatRunAScriptAreFoundByEitherName(identifier: String?, path: String) {
        #expect(ProcessIdentity(path: path, codeIdentifier: identifier).isScriptingTool)
    }

    @Test(arguments: [
        ("com.apple.Safari", "/Applications/Safari.app/Contents/MacOS/Safari"), ("com.apple.Terminal", "/System/Applications/Terminal.app"),
        ("com.apple.mDNSResponder", "/usr/sbin/mDNSResponder"), ("com.apple.sharingd", "/usr/libexec/sharingd"), (nil, "/usr/libexec/nsurlsessiond"), (nil, ""),
        ("com.apple.nsurlsessiond", "/usr/libexec/nsurlsessiond"), ("com.apple.dt.Xcode", "/Applications/Xcode.app/Contents/MacOS/Xcode")
    ])
    func ordinaryApplePrograms(identifier: String?, path: String) {
        #expect(!ProcessIdentity(path: path, codeIdentifier: identifier).isScriptingTool)
    }
}
