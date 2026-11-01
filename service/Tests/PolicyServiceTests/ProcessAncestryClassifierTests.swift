import Foundation
import PolicyWire
import Testing

@testable import PolicyService

/// How a client's origin is decided from its process and its parents.
struct ProcessAncestryClassifierTests {
    /// A chain: the client (pid 1000) under `depth - 1` plain parents, then `host`, then launchd.
    private func origin(host: String, depth: Int) -> ClientOrigin {
        var table: [Int32: ProcessAncestryClassifier.Entry] = [:]
        for level in 0..<(depth - 1) { table[Int32(1000 + level)] = .init(path: "/bin/level\(level)", parent: Int32(1001 + level)) }
        table[Int32(1000 + depth - 1)] = .init(path: host, parent: 1)
        let lookup = table
        return ProcessAncestryClassifier(lookup: { lookup[$0] }).origin(ofProcess: 1000)
    }

    /// Pins invariants.md X08: every terminal application and scripting host, and the eight-level limit.
    @Test("every terminal and scripting host path is recognised within the eight level limit")
    func everyHostPathAndTheEightLevelLimit() {
        #expect(
            ProcessAncestryClassifier.terminalApplications == [
                "/Terminal.app/", "/iTerm.app/", "/iTerm2.app/", "/Ghostty.app/", "/WezTerm.app/", "/Alacritty.app/", "/kitty.app/", "/Warp.app/",
                "/Hyper.app/", "/Tabby.app/"
            ])
        #expect(
            ProcessAncestryClassifier.scriptingHosts == [
                "/Script Editor.app/", "/Automator.app/", "/System Events.app/", "/Script Debugger.app/", "/Keyboard Maestro Engine.app/",
                "/usr/bin/osascript", "/usr/bin/osacompile"
            ])
        for fragment in ProcessAncestryClassifier.terminalApplications {
            #expect(origin(host: "/Applications" + fragment + "Contents/MacOS/x", depth: 3) == .terminal, "\(fragment)")
        }
        for fragment in ProcessAncestryClassifier.scriptingHosts {
            let path = fragment.hasPrefix("/usr/") ? fragment : "/System/Applications" + fragment + "Contents/MacOS/x"
            #expect(origin(host: path, depth: 3) == .guiScripting, "\(fragment)")
        }
        // The client itself counts as level one; the eighth process is still looked at, the ninth is not.
        #expect(origin(host: "/Applications/Terminal.app/Contents/MacOS/Terminal", depth: 1) == .terminal)
        #expect(origin(host: "/Applications/Terminal.app/Contents/MacOS/Terminal", depth: 8) == .terminal)
        #expect(origin(host: "/Applications/Terminal.app/Contents/MacOS/Terminal", depth: 9) == .direct)
        #expect(origin(host: "/usr/bin/osascript", depth: 9) == .direct)
        // Scripting is checked before terminals when one path matches both lists.
        #expect(origin(host: "/Applications/Terminal.app/Contents/Resources/usr/bin/osascript", depth: 2) == .guiScripting)
    }
}
