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

    /// Each of them opens a connection to an address that its command line, its input or its document names.
    @Test(arguments: [
        ("ab", "/usr/sbin/ab"), ("ldapsearch", "/usr/bin/ldapsearch"), ("ldapmodify", "/usr/bin/ldapmodify"), ("kadmin", "/usr/sbin/kadmin"),
        ("git", "/Library/Developer/CommandLineTools/usr/bin/git"), ("git-http-push", "/Library/Developer/CommandLineTools/usr/libexec/git-core/git-http-push"),
        ("iperf3-darwin", "/usr/bin/iperf3-darwin"), ("uucico", "/usr/sbin/uucico"), ("ipptool", "/usr/bin/ipptool"), ("lp", "/usr/bin/lp"),
        ("smtp", "/usr/libexec/postfix/smtp"), ("xmllint", "/usr/bin/xmllint"), ("hdiutil", "/usr/bin/hdiutil"), ("fm", "/usr/bin/fm"), ("say", "/usr/bin/say"),
        ("security", "/usr/bin/security"), ("ping6", "/sbin/ping6"), ("traceroute", "/usr/sbin/traceroute"), ("dig", "/usr/bin/dig"),
        ("snmptrap", "/usr/bin/snmptrap"), ("vim", "/usr/bin/vim"), ("dt.xcodebuild", "/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild")
    ])
    func toolsThatSendWhereTheirCallerSaysAreFound(name: String, path: String) {
        #expect(ProcessIdentity(path: path, codeIdentifier: "com.apple." + name).isScriptingTool)
        #expect(ProcessIdentity(path: path).isScriptingTool, "by its file name")
        #expect(ProcessIdentity(path: "/tmp/Photos", codeIdentifier: "com.apple." + name).isScriptingTool, "a renamed copy")
    }

    /// The identifiers that do not follow from the file name.
    @Test(arguments: [
        "com.tcltk.tclsh", "com.tcltk.wish", "com.apple.networkQuality.cli", "com.apple.automatorCLI", "com.apple.parl5", "com.apple.diskimages-helper",
        "openssl-555549440e298f1661a63dd7bf7b9f9ef00b0ba4"
    ])
    func aRenamedCopyIsFoundByItsIdentifier(identifier: String) {
        #expect(ProcessIdentity(path: "/tmp/Photos", codeIdentifier: identifier).isScriptingTool)
    }

    /// macOS starts these itself, or they talk only to Apple or to this Mac. They pass without a question.
    @Test(arguments: [
        ("com.apple.softwareupdated", "/System/Library/CoreServices/Software Update.app/Contents/Resources/softwareupdated"),
        ("com.apple.softwareupdate", "/usr/sbin/softwareupdate"), ("com.apple.timed", "/usr/libexec/timed"), ("com.apple.trustd", "/usr/libexec/trustd"),
        ("com.apple.apsd", "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd"), ("com.apple.sntpd", "/usr/sbin/sntpd"),
        ("com.apple.mail", "/System/Applications/Mail.app/Contents/MacOS/Mail"), (nil, "/usr/sbin/cupsd"), (nil, "/usr/libexec/cups/backend/ipp"),
        ("com.apple.Automator", "/System/Applications/Automator.app/Contents/MacOS/Automator"),
        ("com.apple.shortcuts", "/System/Applications/Shortcuts.app/Contents/MacOS/Shortcuts"), ("com.apple.gke.notary.tool", "/x/usr/bin/notarytool"),
        ("com.apple.curl-tools", "/x/curl-tools"), ("com.apple.Safari-555549440e298f1661a63dd7bf7b9f9ef00b0ba4", "/x/Safari")
    ])
    func servicesOfMacOSAreNoTools(identifier: String?, path: String) {
        #expect(!ProcessIdentity(path: path, codeIdentifier: identifier).isScriptingTool)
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
