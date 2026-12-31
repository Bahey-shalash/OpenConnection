import Foundation

/// Apple's own programs that do what somebody else's script or command line says: interpreters, shells and transfer tools. Their signature
/// says who wrote the program, not who wrote the script, so "Allow apps from Apple" does not cover them.
public enum ScriptingTools {
    static let names: Set<String> = [
        "perl", "python", "ruby", "php", "osascript", "tclsh", "wish", "expect", "swift", "swift-frontend",  // interpreters
        "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh",  // shells
        "curl", "nscurl", "git-remote-http", "nc", "ssh", "scp", "sftp", "rsync", "openrsync", "openssl", "ftp", "tftp", "telnet"  // transfer tools
    ]

    /// Whether the signature's code identifier or the file name is one of the tools, whatever its version (`com.apple.perl5`,
    /// `python3.9`). Either is enough: a renamed copy keeps its identifier, and the file name is all there is without one.
    public static func contains(codeIdentifier: String?, path: String) -> Bool {
        let identifier = codeIdentifier.map { $0.hasPrefix("com.apple.") ? String($0.dropFirst("com.apple.".count)) : $0 }
        return [identifier, (path as NSString).lastPathComponent].contains { $0.map { names.contains(unversioned($0)) } ?? false }
    }

    /// `name` without the version it ends with: `python3.9` and `perl5` lose it, `openssl` stays.
    private static func unversioned(_ name: String) -> String {
        var name = name.lowercased()[...]
        while let last = name.last, last.isNumber || last == "." || last == "-" { name.removeLast() }
        return String(name)
    }
}

extension ProcessIdentity {
    /// See `ScriptingTools`.
    public var isScriptingTool: Bool { ScriptingTools.contains(codeIdentifier: codeIdentifier, path: path) }
}
