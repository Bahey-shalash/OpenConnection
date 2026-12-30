import Foundation

/// The developer switches, the `OPENCONNECTION_*` environment variables (app/README.md). The app reads them here and nowhere else. A
/// distribution build is compiled without `OPENCONNECTION_DEVELOPMENT` and sees none of them (deployment/README.md).
public struct DevelopmentSwitches: Sendable {
    #if OPENCONNECTION_DEVELOPMENT
        public static let compiledIn = true
    #else
        public static let compiledIn = false
    #endif
    /// Those of this process.
    public static let current = DevelopmentSwitches(ProcessInfo.processInfo.environment)

    /// Every switch that is set, by its variable's name.
    let all: [String: String]

    /// `compiledIn` is this build's own answer, unless a test asks for the other one.
    public init(_ environment: [String: String], compiledIn: Bool = DevelopmentSwitches.compiledIn) {
        all = compiledIn ? environment.filter { $0.key.hasPrefix("OPENCONNECTION_") } : [:]
    }

    public subscript(_ name: String) -> String? { all[name] }
}
