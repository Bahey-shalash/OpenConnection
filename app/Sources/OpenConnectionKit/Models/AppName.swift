import Foundation

/// What a program is called and what sort of program it is, worked out from its path alone, so that a list of apps reads like the Dock
/// and not like a file system.
public enum AppName {
    public enum Kind: Equatable, Sendable {
        case app, partOfMacOS, tool
        public var title: String {
            switch self {
            case .app: tr("App")
            case .partOfMacOS: tr("Part of macOS")
            case .tool: tr("Command line tool")
            }
        }
    }
    /// "Safari" for `/Applications/Safari.app/Contents/MacOS/Safari`; the file's own name for a program outside an app.
    public static func of(_ path: String) -> String {
        guard let end = path.range(of: ".app/") else {
            let name = (path as NSString).lastPathComponent
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return (String(path[..<end.lowerBound]) as NSString).lastPathComponent
    }
    public static func kind(_ path: String) -> Kind {
        let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]
        if system.contains(where: path.hasPrefix) { return .partOfMacOS }
        return isApp(path) ? .app : .tool
    }
    /// Whether the path is an app or lies inside one.
    public static func isApp(_ path: String) -> Bool { path.contains(".app/") || path.hasSuffix(".app") }
}
