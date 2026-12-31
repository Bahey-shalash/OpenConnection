import Foundation

/// Apple's own programs that do what somebody else's script or command line says: interpreters, shells and every command line program that
/// opens a connection to an address it is given. Their signature says who wrote the program, not who chose the address, so "Allow apps from
/// Apple" does not cover them.
///
/// The list comes from going through the command line programs of macOS and of Xcode that can use the network. Left out are the services
/// macOS starts itself, the programs that talk only to Apple or to this Mac, and those that hand the address to a service of macOS.
public enum ScriptingTools {
    static let names: Set<String> = [
        // Interpreters, and programs that run a script or a command given to them.
        "perl", "parl", "parldyn", "python", "ruby", "php", "osascript", "automatorcli", "tclsh", "com.tcltk.tclsh", "wish", "wish shell", "com.tcltk.wish",
        "expect", "vim", "lldb", "lldb-dap", "lldb-mcp", "swift", "swift-frontend", "swift-package", "sourcekit-lsp", "xcodebuild", "dt.xcodebuild",
        // Shells.
        "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh",
        // Transfers.
        "curl", "nscurl", "nc", "ab", "ssh", "ssh-keyscan", "scp", "sftp", "rsync", "openrsync", "openssl", "ftp", "tftp", "telnet", "uucico", "cu", "git",
        "git-remote-http", "git-http-fetch", "git-http-push", "git-imap-send", "iperf3-darwin", "ibv_uc_pingpong",
        // Mail delivery: whoever writes a mail chooses the server it goes to.
        "smtp", "lmtp", "smtp-source", "qmqp-source",
        // Documents and disk images read from an address, and small tools that take a server.
        "xmllint", "xsltproc", "xmlcatalog", "textutil", "hdiutil", "diskimages-helper", "asr", "swcutil", "fm", "say", "syslog", "talk", "finger", "whois",
        // Directory and sign-in servers.
        "ldapsearch", "ldapmodify", "ldapdelete", "ldapmodrdn", "ldapcompare", "ldappasswd", "ldapwhoami", "ldapexop", "kinit", "kpasswd", "kgetcred",
        "kadmin", "ktutil",
        // Print servers.
        "ipptool", "ippfind", "lp", "lpr", "lpq", "lprm", "lpstat", "lpoptions", "lpadmin", "lpinfo", "lpmove", "lpc", "cancel", "cupsaccept", "cupsctl",
        // Tests and questions about a network, a name or a certificate.
        "ping", "fping", "traceroute", "dig", "delv", "host", "nslookup", "nsupdate", "sntp", "networkquality", "networkquality.cli", "ocspcheck", "security",
        "rpcinfo", "showmount", "spray", "snmpbulkget", "snmpbulkwalk", "snmpdelta", "snmpdf", "snmpget", "snmpgetnext", "snmpnetstat", "snmpset",
        "snmpstatus", "snmptable", "snmptest", "snmptrap", "snmpusm", "snmpvacm", "snmpwalk", "agentxtrap"
    ]

    /// Whether the signature's code identifier or the file name is one of the tools, whatever its version (`com.apple.perl5`,
    /// `python3.9`). Either is enough: a renamed copy keeps its identifier, and the file name is all there is without one.
    public static func contains(codeIdentifier: String?, path: String) -> Bool {
        let identifier = codeIdentifier.map { $0.hasPrefix("com.apple.") ? String($0.dropFirst("com.apple.".count)) : $0 }
        return [identifier, (path as NSString).lastPathComponent].contains { $0.map { names.contains(unversioned($0)) } ?? false }
    }

    /// `name` without the version it ends with: `python3.9` and `perl5` lose it, `openssl` stays. The hash that a tool signed without a name of
    /// its own carries (`openssl-` and 40 digits) goes too.
    private static func unversioned(_ name: String) -> String {
        var name = name.lowercased()[...]
        if let dash = name.lastIndex(of: "-"), name[dash...].count == 41, name[dash...].dropFirst().allSatisfy(\.isHexDigit) { name = name[..<dash] }
        while let last = name.last, last.isNumber || last == "." || last == "-" { name.removeLast() }
        return String(name)
    }
}

extension ProcessIdentity {
    /// See `ScriptingTools`.
    public var isScriptingTool: Bool { ScriptingTools.contains(codeIdentifier: codeIdentifier, path: path) }
}
