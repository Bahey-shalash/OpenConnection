import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// The classifier over a scripted table, and over the real process table.
@Suite(.tags(.integration))
struct ProcessAncestryClassifierIntegrationTests {
    @Test("the classifier finds terminals and scripting hosts in the parent chain")
    func processAncestryClassifierFindsTerminalsAndScriptingHostsInTheParentChain() {
        let table: [Int32: ProcessAncestryClassifier.Entry] = [
            100: .init(path: "/usr/local/bin/oc-tool", parent: 90),
            90: .init(path: "/bin/zsh", parent: 80),
            80: .init(path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", parent: 1),
            200: .init(path: "/Applications/OpenConnection.app/Contents/MacOS/OpenConnection", parent: 1),
            300: .init(path: "/usr/local/bin/oc-tool", parent: 301), 301: .init(path: "/usr/bin/osascript", parent: 1),
            400: .init(path: "/usr/local/bin/oc-tool", parent: 401), 401: .init(path: "/Applications/iTerm.app/Contents/MacOS/iTerm2", parent: 1),
            500: .init(path: "/bin/a", parent: 501), 501: .init(path: "/bin/b", parent: 500)  // a cycle must end
        ]
        let classifier = ProcessAncestryClassifier(lookup: { table[$0] })
        #expect(classifier.origin(ofProcess: 100) == .terminal)
        #expect(classifier.origin(ofProcess: 200) == .direct)
        #expect(classifier.origin(ofProcess: 300) == .guiScripting)
        #expect(classifier.origin(ofProcess: 400) == .terminal)
        #expect(classifier.origin(ofProcess: 500) == .direct)
        #expect(classifier.origin(ofProcess: 9999) == .direct, "an unknown process is not a terminal")
        // The real process table: this test process has a path and a parent.
        let me = ProcessAncestryClassifier.systemLookup(getpid())
        #expect(me?.path != nil)
        #expect((me?.parent ?? 0) > 0)
    }
}
