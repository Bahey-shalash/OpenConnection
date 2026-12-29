import Testing

@testable import OpenConnectionKit

/// What a program is called on the pages people read, from its path alone.
struct AppNameTests {
    @Test(
        "an app is called what Finder calls it, and a program outside an app by its file",
        arguments: [
            ("/Applications/Safari.app/Contents/MacOS/Safari", "Safari"),
            ("/Applications/Arc.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", "Arc"),
            ("/Applications/Safari.app", "Safari"), ("/usr/bin/curl", "curl"), ("tool", "tool")
        ])
    func appIsCalledWhatFinderCallsIt(path: String, name: String) {
        #expect(AppName.of(path) == name)
    }

    @Test("a program is an app, a part of macOS or a command line tool")
    func programIsAnAppAPartOfMacOSOrACommandLineTool() {
        #expect(AppName.kind("/Applications/Safari.app/Contents/MacOS/Safari") == .app)
        #expect(AppName.kind("/Applications/Safari.app") == .app)
        #expect(AppName.kind("/usr/sbin/mDNSResponder") == .partOfMacOS)
        #expect(AppName.kind("/System/Library/PrivateFrameworks/ApplePushService.framework/apsd") == .partOfMacOS)
        #expect(AppName.kind("/usr/bin/curl") == .tool)
    }
}
