import Foundation

// What programs did for the first time (29 December 2026): new servers, new programs, and what followed an update. Worked out from the
// recorded history when it is asked for; it changes no verdict. An optional agent call (invariants.md X14) for the caller's own programs.

public struct TrafficNewActivityQuery: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    /// How far back to look: 1 ... 7,776,000 (90 days).
    public var windowSeconds: Int64
    /// The program's executable path, exactly; nil means every program.
    public var process: String?
    /// With `process`: from its latest update on, instead of `windowSeconds`.
    public var sinceUpdate: Bool?
    public static let maximumWindowSeconds: Int64 = 90 * 86_400
    public init(windowSeconds: Int64 = 86_400, process: String? = nil, sinceUpdate: Bool? = nil) {
        self.windowSeconds = windowSeconds
        self.process = process
        self.sinceUpdate = sinceUpdate
    }
}

public struct NewServerRow: Codable, Equatable, Sendable {
    /// The site (`example.com` for every host below it), or an address without a name.
    public var name: String
    public var firstSeen: Int64
    public var hosts: Int
    public var connections: UInt64
    public var allowed: UInt64
    public var denied: UInt64
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    /// No other program of the user had talked to it before.
    public var newToUser: Bool
    public init(
        name: String, firstSeen: Int64, hosts: Int, connections: UInt64, allowed: UInt64, denied: UInt64, bytesIn: UInt64, bytesOut: UInt64,
        newToUser: Bool
    ) {
        self.name = name
        self.firstSeen = firstSeen
        self.hosts = hosts
        self.connections = connections
        self.allowed = allowed
        self.denied = denied
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.newToUser = newToUser
    }
}

public struct ProgramActivityRow: Codable, Equatable, Sendable {
    /// `notable`: a program that seldom talks to new servers did. `newProgram`: its first connections. `learning`: known for less than three
    /// days. `routine`: new servers are usual for it, as for a browser. `updated`: only a new build, no new server.
    public enum Kind: String, Codable, Sendable { case notable, newProgram, learning, routine, updated }
    public var process: String
    public var kind: Kind
    public var firstSeen: Int64
    /// New servers a day before the time asked about.
    public var usualPerDay: Double
    public var newServerCount: Int
    /// The newest ones, at most `maximumServers`.
    public var newServers: [NewServerRow]
    /// When another build of the program first connected, within the time asked about.
    public var updates: [Int64]
    public static let maximumServers = 50
    public init(
        process: String, kind: Kind, firstSeen: Int64, usualPerDay: Double, newServerCount: Int, newServers: [NewServerRow], updates: [Int64]
    ) {
        self.process = process
        self.kind = kind
        self.firstSeen = firstSeen
        self.usualPerDay = usualPerDay
        self.newServerCount = newServerCount
        self.newServers = newServers
        self.updates = updates
    }
}

public struct TrafficNewActivity: Codable, Equatable, Sendable {
    public var since: Int64
    public var until: Int64
    /// When the history begins; before it nothing is known, so everything soon after it looks new.
    public var historyStart: Int64?
    /// False while the history is switched off: nothing new is noticed then.
    public var recording: Bool
    /// At most `maximumPrograms`, the notable ones first.
    public var programs: [ProgramActivityRow]
    public var programCount: Int
    public static let maximumPrograms = 100
    public init(since: Int64, until: Int64, historyStart: Int64?, recording: Bool, programs: [ProgramActivityRow], programCount: Int) {
        self.since = since
        self.until = until
        self.historyStart = historyStart
        self.recording = recording
        self.programs = programs
        self.programCount = programCount
    }
}
