import Foundation
import AgentClient
import PolicyCore
import PolicyWire
import Synchronization

/// Everything the commands need from the service. The real implementation wraps `AgentClient`; tests use a fake.
public protocol ServiceAPI: Sendable {
    var principal: AgentPrincipal { get }
    func revisions() async throws -> ConfigurationRevisions
    func configuration(includeBlocklistRules: Bool) async throws -> ConfigurationSnapshot
    func updateConfiguration(_ change: ConfigurationChange) async throws -> ConfigurationChangeResult
    func settings() async throws -> SettingsSnapshot
    func updateSettings(_ change: SettingsChange) async throws -> ConfigurationRevisions
    func history() async throws -> UserHistorySnapshot
    func trafficConnections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow]
    func trafficTop(_ query: TrafficTopQuery) async throws -> [TrafficRank]
    func trafficOverview() async throws -> TrafficOverview
    func activeProfile() async throws -> ActiveProfileState
    func setActiveProfile(_ id: String?) async throws -> ActiveProfileState
    func subscriptions() async throws -> [SubscriptionInfo]
    func updateSubscription(id: String, force: Bool) async throws -> SubscriptionUpdateResult
    /// Seconds between automatic updates (at least 3600), or 0 for "only when asked". Added 28 October 2026.
    func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo
    // Added 27 October 2026.
    func recryptConfiguration(expectedRevision: UInt64, newKeyIdentifier: String) async throws -> RecryptResult
    func logCategories() async throws -> [LogCategoryInfo]
    func setLogCategory(name: String, level: LogLevel) async throws -> [LogCategoryInfo]
    /// DNS dashboard and log, and the world-map summary.
    func dnsMetrics() async throws -> DNSMetricsSnapshot
    func dnsLog(_ filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult
    func trafficGeoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary
    /// The destination list and the history erase (added 30 October 2026); the defaults below answer "not supported".
    func trafficDestinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow]
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult
    func acceptStatisticsRollback() async throws -> TrafficStoreStatus
    func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus
    func filterVerification() async throws -> FilterVerificationStatus
    /// Which rule decides about a connection now (added 29 December 2026); the default below answers "not supported".
    func explain(_ request: ExplainRequest) async throws -> ExplainReply
    func trafficNewActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity
    /// Suggests a rule for the owner to decide about (added 30 December 2026); the default below answers "not supported".
    func proposeRule(_ proposal: RuleProposal) async throws -> RuleProposalResult
}
extension ServiceAPI {
    /// The configuration with every list. One that the service left out would be written to a file as an empty list, and going back to that
    /// file would empty it.
    func completeConfiguration() async throws -> ConfigurationSnapshot {
        let snapshot = try await configuration(includeBlocklistRules: true)
        guard snapshot.pausedLists?.isEmpty != false else {
            throw CLIError.failure(
                "some blocklists are off until they are updated or the Mac restarts (openconnection status names them), so the rules are not complete")
        }
        return snapshot
    }
}

public extension ServiceAPI {
    func setSubscriptionSchedule(id: String, seconds: Double) async throws -> SubscriptionInfo {
        throw CLIError.unsupported("this service has no schedule call")
    }
    func dnsMetrics() async throws -> DNSMetricsSnapshot { throw CLIError.unsupported("this service has no DNS metrics call") }
    func dnsLog(_ filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult { throw CLIError.unsupported("this service has no DNS log call") }
    func trafficGeoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
        throw CLIError.unsupported("this service has no geo summary call")
    }
    func trafficDestinations(_ query: TrafficDestinationsQuery) async throws -> [TrafficDestinationRow] {
        throw CLIError.unsupported("this service has no destination call")
    }
    func eraseHistory(includeRuleUsage: Bool) async throws -> EraseHistoryResult {
        throw CLIError.unsupported("this service has no erase call")
    }
    func acceptStatisticsRollback() async throws -> TrafficStoreStatus {
        throw CLIError.unsupported("this service has no rollback call")
    }
    func subscriptionStoreStatus() async throws -> SubscriptionStoreStatus { SubscriptionStoreStatus() }
    func filterVerification() async throws -> FilterVerificationStatus { throw CLIError.unsupported("this service does not report its filter") }
    func trafficNewActivity(_ query: TrafficNewActivityQuery) async throws -> TrafficNewActivity {
        throw CLIError.unsupported("this service cannot list new activity")
    }
    func explain(_ request: ExplainRequest) async throws -> ExplainReply { throw CLIError.unsupported("this service cannot explain decisions") }
    func proposeRule(_ proposal: RuleProposal) async throws -> RuleProposalResult { throw CLIError.unsupported("this service takes no suggested rules") }
}

public protocol TextSink: Sendable {
    func write(_ text: String)
    /// Why a write failed, or nil when everything written arrived.
    var failure: String? { get }
}
public extension TextSink { var failure: String? { nil } }

/// A standard stream. The first failure is kept and stops the writing: `CLI.run` then exits with a failure, so a list saved to a full disk is
/// not taken for the whole list.
public final class HandleSink: TextSink {
    private let handle: FileHandle
    private let firstFailure = Mutex<String?>(nil)
    public init(_ handle: FileHandle) { self.handle = handle }
    public var failure: String? { firstFailure.withLock { $0 } }
    public func write(_ text: String) {
        firstFailure.withLock { failure in
            guard failure == nil else { return }
            do { try handle.write(contentsOf: Data(text.utf8)) } catch { failure = error.localizedDescription }
        }
    }
}

/// Where and how to reach the service. Taken from global options and `OPENCONNECTION_*` environment variables.
public struct ConnectionOptions: Equatable, Sendable {
    public var serviceName: String?
    public var team: String?
    public var bundleIdentifier: String?
    public var codeHash: String?
    public var timeoutSeconds: Double = 10
    public var privileged = true
    public init() {}
    /// Mach service and daemon identity of an installed OpenConnection (see `FirstRunSetup` in daemon-host).
    public static func installed(team: String) -> ConnectionOptions {
        var options = ConnectionOptions()
        options.serviceName = ServiceNames.agentMachService
        options.team = team
        options.bundleIdentifier = ServiceNames.daemonBundleIdentifier
        return options
    }
}

public struct CLIEnvironment: Sendable {
    public var connect: @Sendable (ConnectionOptions) throws -> any ServiceAPI
    public var stdout: any TextSink
    public var stderr: any TextSink
    public var readFile: @Sendable (String) throws -> Data
    public var readStandardInput: @Sendable () throws -> Data
    /// Writes a new file with owner-only permissions; with `replace` false it fails when the file exists.
    public var writeFile: @Sendable (String, Data, Bool) throws -> Void
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (Double) async throws -> Void
    public var timeZone: TimeZone
    public var environment: [String: String]
    public var currentUserID: UInt32
    public var userIDForName: @Sendable (String) -> UInt32?
    public var clientOrigin: @Sendable () -> ClientOrigin
    /// The program at a path as the filter would name it (`explain --app`).
    public var programIdentity: @Sendable (String) throws -> ProcessIdentity
    /// Whether the program at a path is signed by Apple itself (`explain --app`).
    public var isAppleProgram: @Sendable (String) -> Bool
    /// Reads a file below a folder, and never through a link (`policy-file`): its path in the folder, then the folder.
    public var readListFile: @Sendable (String, String) throws -> Data
    /// Writes a file below a folder, which is made if it is not there: the bytes, its path in the folder, the folder. A file that is there is
    /// replaced only when the last value is true, and a link never.
    public var writeListFile: @Sendable (Data, String, String, Bool) throws -> Void
    /// Whether anything at all has that name in a folder: a file, a folder, or a link that leads nowhere. It throws when that cannot be told.
    public var listFileExists: @Sendable (String, String) throws -> Bool
    /// The test for a name such as `co.uk`, with every site of a country below it. Nil when this copy of the tool has no list of them.
    public var publicSuffixTest: @Sendable () -> (@Sendable (String) -> Bool)?
    /// The service this tool belongs to when it is the one signed with the app: the installed policy service, pinned to the team that signed the
    /// tool, wherever it is started from. nil for an unsigned or separately built tool, which must be told.
    public var installedService: ConnectionOptions? = nil
    /// Removes the CSV file and its state file that an older app kept in the user's Library, and returns the names removed (`erase-history`).
    public var removeLeftoverDestinations: @Sendable () throws -> [String] = { [] }
    public init(
        connect: @escaping @Sendable (ConnectionOptions) throws -> any ServiceAPI, stdout: any TextSink, stderr: any TextSink,
        readFile: @escaping @Sendable (String) throws -> Data, readStandardInput: @escaping @Sendable () throws -> Data,
        writeFile: @escaping @Sendable (String, Data, Bool) throws -> Void, now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (Double) async throws -> Void, timeZone: TimeZone, environment: [String: String],
        currentUserID: UInt32, userIDForName: @escaping @Sendable (String) -> UInt32?, clientOrigin: @escaping @Sendable () -> ClientOrigin,
        programIdentity: @escaping @Sendable (String) throws -> ProcessIdentity, isAppleProgram: @escaping @Sendable (String) -> Bool,
        readListFile: @escaping @Sendable (String, String) throws -> Data,
        writeListFile: @escaping @Sendable (Data, String, String, Bool) throws -> Void, listFileExists: @escaping @Sendable (String, String) throws -> Bool,
        publicSuffixTest: @escaping @Sendable () -> (@Sendable (String) -> Bool)?
    ) {
        self.connect = connect
        self.stdout = stdout
        self.stderr = stderr
        self.readFile = readFile
        self.readStandardInput = readStandardInput
        self.writeFile = writeFile
        self.now = now
        self.sleep = sleep
        self.timeZone = timeZone
        self.environment = environment
        self.currentUserID = currentUserID
        self.userIDForName = userIDForName
        self.clientOrigin = clientOrigin
        self.programIdentity = programIdentity
        self.isAppleProgram = isAppleProgram
        self.readListFile = readListFile
        self.writeListFile = writeListFile
        self.listFileExists = listFileExists
        self.publicSuffixTest = publicSuffixTest
    }
}

/// Exit codes: 0 success, 1 failure, 2 usage error, 3 not supported by this stack.
public struct CLIError: Error, Equatable, CustomStringConvertible {
    public enum Kind: Int32, Sendable { case failure = 1, usage = 2, unsupported = 3 }
    public let kind: Kind
    public let message: String
    /// Further lines below the message. Each is printed as a line of its own; a line break inside one of them or the message is not.
    public var lines: [String] = []
    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
    public static func failure(_ m: String, lines: [String] = []) -> CLIError {
        var error = CLIError(.failure, m)
        error.lines = lines
        return error
    }
    public static func usage(_ m: String) -> CLIError { .init(.usage, m) }
    public static func unsupported(_ m: String) -> CLIError { .init(.unsupported, "not supported: " + m) }
    public var description: String { message }
}

/// Per-run context handed to every command. The service connection is opened on first use, so help and the
/// commands that need no service work without one.
public final class CommandContext: @unchecked Sendable {
    public let env: CLIEnvironment
    public let connection: ConnectionOptions
    private let lock = NSLock()
    private var cached: (any ServiceAPI)?
    public init(env: CLIEnvironment, connection: ConnectionOptions) {
        self.env = env
        self.connection = connection
    }
    public func service() throws -> any ServiceAPI {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let made = try env.connect(connection)
        cached = made
        return made
    }
    /// One line of text output. It is cleaned on the way out, because almost any line can quote a name, a path or something a file said.
    public func out(_ line: String) { raw(Format.printable(line)) }
    /// Output that is laid out already and goes out as it is: JSON, a table (its cells are cleaned), lines that were cleaned one by one.
    public func raw(_ text: String) { env.stdout.write(text.hasSuffix("\n") ? text : text + "\n") }
    /// One line for standard error, cleaned as `out` is.
    public func err(_ line: String) { env.stderr.write(Format.printable(line) + "\n") }
}
