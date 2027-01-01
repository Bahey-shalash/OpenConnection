import Foundation
import PolicyCore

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
    /// "Safari" for `/Applications/Safari.app/Contents/MacOS/Safari`, "Maps and Places" for a part of macOS that people know by what it
    /// does, and the file's own name for any other program outside an app.
    public static func of(_ path: String) -> String {
        // Some of them are apps to the file system, and had their file's name beside the plain one the other lists used.
        if let plain = plainName(path) { return plain }
        guard let end = path.range(of: ".app/") else {
            let name = ofProcess(path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return file(String(path[..<end.lowerBound]))
    }
    /// The name of the one program at `path`, even if it lies inside an app: a plain name for a part of macOS that has one, else its file.
    public static func ofProcess(_ path: String) -> String { plainName(path) ?? file(path) }
    /// The file's own name, for a program that `of` calls something else. Shown beside the plain name, so that nothing is hidden.
    public static func fileBehindPlainName(_ path: String) -> String? { plainName(path) == nil ? nil : file(path) }

    public static func kind(_ path: String) -> Kind {
        let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"]
        if system.contains(where: path.hasPrefix) { return .partOfMacOS }
        return isApp(path) ? .app : .tool
    }
    /// Whether the path is an app or lies inside one.
    public static func isApp(_ path: String) -> Bool { path.contains(".app/") || path.hasSuffix(".app") }

    // MARK: parts of macOS

    /// The file's name as it may be shown inside a sentence. Line breaks and characters that reverse the reading order, which a file name
    /// may hold, would change how the server behind the name reads.
    static func file(_ path: String) -> String {
        guard path.hasPrefix(ProcessIdentity.unknownProgramPrefix) else {
            var shown = String.UnicodeScalarView()
            for scalar in (path as NSString).lastPathComponent.unicodeScalars {
                let reorders = (0x2028...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
                shown.append(reorders || scalar.properties.generalCategory == .control ? "?" : scalar)
            }
            return String(shown)
        }
        return tr("Unknown program (%@)", String(path.dropFirst(ProcessIdentity.unknownProgramPrefix.count)))
    }
    /// Only for a program in a folder that macOS itself protects. A program elsewhere may call itself anything, so it keeps its file name.
    private static func plainName(_ path: String) -> String? {
        guard kind(path) == .partOfMacOS else { return nil }
        return plainNames[file(path)].map { tr($0) }
    }
    /// What the background programs of macOS that go online most are for.
    static let plainNames = [
        "accountsd": "Internet Accounts", "akd": "Apple Account", "airportd": "Wi-Fi", "amsaccountsd": "App Store Account",
        "analyticsd": "Apple Analytics", "appstoreagent": "App Store Updates", "apsd": "Push Notifications", "assistantd": "Siri", "bird": "iCloud Drive",
        "calaccessd": "Calendar", "cloudd": "iCloud", "cloudphotod": "iCloud Photos",
        "com.apple.Safari.SafeBrowsing.Service": "Dangerous Website Check", "com.apple.geod": "Maps and Places", "com.apple.WebKit.Networking": "Web Pages",
        "configd": "Network Settings", "findmydeviced": "Find My", "geod": "Maps and Places", "homed": "Home and Accessories",
        "identityservicesd": "iMessage and FaceTime", "imagent": "Messages", "locationd": "Location Services", "mDNSResponder": "Name Lookup",
        "mobileassetd": "macOS Downloads", "networkserviceproxy": "Private Relay", "nsurlsessiond": "Background Downloads", "parsec-fbf": "Siri Suggestions",
        "parsecd": "Siri Suggestions", "promotedcontentd": "Apple Ads", "rapportd": "Nearby Devices", "remindd": "Reminders", "searchpartyd": "Find My Network",
        "sharingd": "AirDrop and Sharing", "softwareupdated": "Software Update", "syspolicyd": "App Safety Check", "timed": "Date and Time", "tipsd": "Tips",
        "triald": "Apple Experiments", "trustd": "Certificate Check", "weatherd": "Weather"
    ]
}
