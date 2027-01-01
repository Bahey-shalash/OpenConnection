import Foundation
import PolicyCore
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

    @Test("a part of macOS that people know by what it does has a plain name, with the file's name behind it")
    func partOfMacOSHasAPlainName() {
        let geod = "/System/Library/PrivateFrameworks/GeoServices.framework/Versions/A/XPCServices/com.apple.geod.xpc/Contents/MacOS/com.apple.geod"
        #expect(AppName.of(geod) == "Maps and Places")
        #expect(AppName.ofProcess(geod) == "Maps and Places")
        #expect(AppName.fileBehindPlainName(geod) == "com.apple.geod")
        #expect(AppName.of("/usr/sbin/mDNSResponder") == "Name Lookup")
        #expect(AppName.of("/usr/libexec/tipsd") == "Tips")
        let safeBrowsing = "/System/Library/PrivateFrameworks/SafariSafeBrowsing.framework/Versions/A/com.apple.Safari.SafeBrowsing.Service"
        #expect(AppName.of(safeBrowsing) == "Dangerous Website Check")
        #expect(AppName.of("/usr/libexec/unknownd") == "unknownd")
        #expect(AppName.fileBehindPlainName("/usr/libexec/unknownd") == nil)
    }

    @Test(
        "a program that only borrows the name of a part of macOS keeps its file name",
        arguments: ["/tmp/geod", "/Users/Shared/softwareupdated", "/Library/Application Support/x/apsd", "/usr/local/bin/trustd"])
    func borrowedNameStaysAFileName(path: String) {
        #expect(AppName.of(path) == (path as NSString).lastPathComponent)
        #expect(AppName.fileBehindPlainName(path) == nil)
    }

    @Test("a program macOS cannot identify is called unknown, with its process number")
    func anUnidentifiedProgramIsCalledUnknown() { #expect(AppName.of("\(ProcessIdentity.unknownProgramPrefix)601-1") == "Unknown program (601-1)") }

    @Test("a part of macOS that comes as an app of its own has the same plain name everywhere")
    func aPartOfMacOSShapedLikeAnAppHasItsPlainName() {
        let ids = "/System/Library/PrivateFrameworks/IDS.framework/identityservicesd.app/Contents/MacOS/identityservicesd"
        #expect(AppName.of(ids) == "iMessage and FaceTime")
        #expect(AppName.of(ids) == AppName.ofProcess(ids))
    }

    @Test("a program is an app, a part of macOS or a command line tool")
    func programIsAnAppAPartOfMacOSOrACommandLineTool() {
        #expect(AppName.kind("/Applications/Safari.app/Contents/MacOS/Safari") == .app)
        #expect(AppName.kind("/Applications/Safari.app") == .app)
        #expect(AppName.kind("/usr/sbin/mDNSResponder") == .partOfMacOS)
        #expect(AppName.kind("/System/Library/PrivateFrameworks/ApplePushService.framework/apsd") == .partOfMacOS)
        #expect(AppName.kind("/usr/bin/curl") == .tool)
    }

    @Test(
        "a file name cannot break or turn around the sentence it stands in",
        arguments: ["/tmp/a\u{202E}b", "/tmp/a\nb", "/tmp/a\u{2028}b", "/tmp/a\u{2067}b", "/Applications/a\u{202E}b.app/Contents/MacOS/x"])
    func aNameCannotReorderTheSentence(path: String) {
        #expect(AppName.of(path) == "a?b")
        #expect(path.contains(".app/") || AppName.ofProcess(path) == "a?b")
    }

    @Test("umlauts, joined emoji and right-to-left names stay as they are", arguments: ["Übersicht", "👩\u{200D}💻", "תוכנה", "برنامج"])
    func ordinaryNamesStay(name: String) {
        #expect(AppName.of("/tmp/" + name) == name)
    }
}
