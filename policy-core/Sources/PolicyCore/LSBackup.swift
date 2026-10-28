import Foundation

// `.lsbackup` codec: reads and writes the vendor's JSON backup (build 8015) and maps it to and from the
// OpenConnection `Configuration`. Evidence and field tables: `private research notes`. Original code.
//
//   data --LSBackupReader--> LSBackupDocument --LSBackupImporter--> Configuration (+ report)
//   Configuration --LSBackupExporter--> LSBackupDocument --JSONEncoder--> data (+ report)
//
// Our own encrypted configuration remains the primary store. This codec is interchange only.

public enum LSBackupError: Error, CustomStringConvertible, Sendable {
    /// The bytes are not a JSON backup (wrong format, or not strict JSON).
    case format(String)
    /// The JSON is not shaped like a backup, or the result violates the model's rules.
    case invalid(String)
    /// `failOnLoss` was requested and information could not be carried across.
    case lossy([LSBackupFinding])
    public var description: String {
        switch self {
        case .format(let message), .invalid(let message): message
        case .lossy(let findings): "Information would be lost (\(findings.count)):\n" + findings.map { "  - \($0)" }.joined(separator: "\n")
        }
    }
}

/// One entry of a loss report. Repeats of the same problem across many rules are folded into one finding with a `count`
/// and the path of the first occurrence.
public struct LSBackupFinding: Equatable, Codable, Sendable, CustomStringConvertible {
    public enum Kind: String, Codable, Sendable {
        /// A key the spec does not list (top level, rule) or that the guessed inner shapes do not know. Ignored.
        case unknownKey
        /// A known key holds a value of the wrong type or an unknown value. Ignored.
        case wrongType
        /// A feature or value that the clone model cannot represent. Ignored.
        case unsupported
        /// A model field with no `.lsbackup` key (export) or no model field (import) was dropped; the rule itself was carried.
        case lossy
        /// A whole rule was left out because carrying it would change what it matches.
        case omittedRule
        /// A temporary rule the vendor's own start-up sweep would remove as well (token-bound or expired lifetime).
        case sweptTemporary
        /// The decoder read an unspecified representation as a best guess (an enum spelling, a missing owner).
        case assumption
        /// A value was rewritten to the model's canonical form.
        case normalized
        /// Bookkeeping that the clone does not keep (creation date, origin, usage counters, factory markers).
        case metadata
        /// The writer's build differs from 8015 or is missing. The file is still read.
        case versionMismatch
        /// A repeated rule was dropped.
        case duplicate
        /// A hint that does not change the result.
        case note
    }
    public var kind: Kind
    public var path: String
    public var key: String?
    public var message: String
    public var count: Int
    public var ruleSkipped: Bool
    public init(kind: Kind, path: String, key: String? = nil, message: String, count: Int = 1, ruleSkipped: Bool = false) {
        self.kind = kind
        self.path = path
        self.key = key
        self.message = message
        self.count = count
        self.ruleSkipped = ruleSkipped
    }
    public var isLoss: Bool { [.unknownKey, .wrongType, .unsupported, .lossy, .omittedRule].contains(kind) }
    public var description: String { "[\(kind.rawValue)] \(path): \(message)" + (count > 1 ? " (\(count) occurrences, first shown)" : "") }
}

public struct LSBackupVersionMismatch: Equatable, Codable, Sendable {
    /// `bundleVersion` of the file, nil when absent.
    public var found: Int?
    public var expected: Int
}

public struct LSBackupReport: Equatable, Codable, Sendable {
    public var findings: [LSBackupFinding]
    /// Rules in the source (backup rules on import, model rules on export).
    public var sourceRuleCount: Int
    /// Rules that made it into the destination.
    public var carriedRuleCount: Int
    public var omittedRuleCount: Int
    public var versionMismatch: LSBackupVersionMismatch?
    public var hasLoss: Bool { findings.contains { $0.isLoss } }
    public var lossFindings: [LSBackupFinding] { findings.filter(\.isLoss) }
    public func findings(of kind: LSBackupFinding.Kind) -> [LSBackupFinding] { findings.filter { $0.kind == kind } }
    /// Keys reported as unknown or of the wrong type, for quick inspection.
    public var unknownKeys: [String] { Array(Set(findings.filter { $0.kind == .unknownKey }.compactMap(\.key))).sorted() }
}

/// Collects findings, folding repeats of the same problem.
struct LSBackupFindings {
    private(set) var items: [LSBackupFinding] = []
    private var index: [String: Int] = [:]
    /// Re-adds a finding made elsewhere, keeping its count.
    mutating func add(_ finding: LSBackupFinding) {
        let fold = "\(finding.kind.rawValue)|\(finding.path)|\(finding.key ?? "")|\(finding.message)|\(finding.ruleSkipped)"
        if let existing = index[fold] {
            items[existing].count += finding.count
            return
        }
        index[fold] = items.count
        items.append(finding)
    }
    mutating func add(_ kind: LSBackupFinding.Kind, path: String, key: String? = nil, scope: String? = nil, _ message: String, ruleSkipped: Bool = false) {
        let fold = "\(kind.rawValue)|\(scope ?? path)|\(key ?? "")|\(message)|\(ruleSkipped)"
        if let existing = index[fold] {
            items[existing].count += 1
            return
        }
        index[fold] = items.count
        items.append(LSBackupFinding(kind: kind, path: path, key: key, message: message, ruleSkipped: ruleSkipped))
    }
}

/// Per-user summary for `restore-model --list`.
public struct LSBackupUserSummary: Equatable, Sendable {
    public var uid: Int
    public var name: String?
    public var fullName: String?
    public var ruleCount: Int
}

public enum LSBackupFormat: String, Sendable {
    case json
    /// `ODREPLOG.0000000`: the vendor's replicated-log `configuration*.xpl` (possibly encrypted).
    case replicatedLog
    /// `LTSN` header, or a 16-byte header followed by `bplist`.
    case legacy
    case unknown
}

public struct LSBackupExportOptions: Sendable {
    /// Written as creation and modification date of every rule (the clone keeps neither).
    public var exportDate: Date
    /// Add the `x-openconnection*` keys that carry what `.lsbackup` cannot, so a restore into OpenConnection is lossless.
    public var includeCloneExtensions: Bool
    /// `factoryRuleSetVersion`. The clone has no factory rules, so the default 0 means "none installed".
    public var factoryRuleSetVersion: Int
    /// The `defaultProfile` (automatic profile switching default). nil leaves the key out.
    public var defaultProfileID: String?
    /// Users to list in `users` in addition to the owners found in rules (for example the exporting user).
    public var additionalUserIDs: [UInt32]
    /// The settings object (`globalDefaults`): top-level keys are written as they are.
    public var globalDefaults: [String: JSONValue]
    /// Throw `LSBackupError.lossy` instead of returning a report that contains lost information.
    public var failOnLoss: Bool
    public init(
        exportDate: Date = Date(), includeCloneExtensions: Bool = false, factoryRuleSetVersion: Int = 0, defaultProfileID: String? = nil,
        additionalUserIDs: [UInt32] = [], globalDefaults: [String: JSONValue] = [:], failOnLoss: Bool = false
    ) {
        self.exportDate = exportDate
        self.includeCloneExtensions = includeCloneExtensions
        self.factoryRuleSetVersion = factoryRuleSetVersion
        self.defaultProfileID = defaultProfileID
        self.additionalUserIDs = additionalUserIDs
        self.globalDefaults = globalDefaults
        self.failOnLoss = failOnLoss
    }
}

public struct LSBackupImportOptions: Sendable {
    /// `backupUID > localUID`. nil is the identity mapping (every user kept). With a mapping, rules and user records
    /// of users that are not in it are not restored; rules that belong to every user are always kept.
    public var userMapping: [UInt32: UInt32]?
    /// The reference time for expiry: an `untilDate` rule that has already expired is not restored.
    public var now: Date
    /// Throw `LSBackupError.lossy` instead of returning a report that contains lost information.
    public var failOnLoss: Bool
    public init(userMapping: [UInt32: UInt32]? = nil, now: Date = Date(), failOnLoss: Bool = false) {
        self.userMapping = userMapping
        self.now = now
        self.failOnLoss = failOnLoss
    }
}

public struct LSBackupExportResult: Sendable {
    public var document: LSBackupDocument
    public var data: Data
    public var report: LSBackupReport
}

public struct LSBackupImportResult: Sendable {
    public var document: LSBackupDocument
    public var configuration: Configuration
    /// The backup's `globalDefaults`, unchanged. The clone does not interpret vendor keys.
    public var globalDefaults: [String: JSONValue]
    /// The backup's `defaultProfile` if it names a profile that was carried over.
    public var defaultProfileID: String?
    public var users: [LSBackupUserSummary]
    public var report: LSBackupReport
}

public enum LSBackup {
    /// The build whose format this codec follows. `bundleVersion` of a file is compared with it.
    public static let writerBundleVersion = 8015
    /// Largest file read (a backup that holds large blocklists is big).
    public static let maximumBytes = 512 * 1024 * 1024

    /// Mirrors the daemon loader's order (spec section 5.3): `ODREPLOG.0000000` header, then `LTSN` / `bplist`, then a leading `{`.
    public static func sniff(_ data: Data) -> LSBackupFormat {
        let bytes = [UInt8](data.prefix(22))
        if data.count > 21, bytes.starts(with: Array("ODREPLOG.0000000".utf8)) { return .replicatedLog }
        if bytes.starts(with: Array("LTSN".utf8)) || (bytes.count >= 22 && bytes[16..<22].elementsEqual(Array("bplist".utf8))) { return .legacy }
        if bytes.first == UInt8(ascii: "{") { return .json }
        return .unknown
    }

    /// Parses the bytes into the typed document and returns the findings of the tolerant read.
    public static func decode(_ data: Data) throws -> (document: LSBackupDocument, report: LSBackupReport) {
        switch sniff(data) {
        case .json: break
        case .replicatedLog:
            throw LSBackupError.format(
                "This is the vendor's replicated-log configuration file (configuration*.xpl), which may be encrypted. Only JSON backups (.lsbackup) are read.")
        case .legacy: throw LSBackupError.format("This is a legacy configuration file. Only JSON backups (.lsbackup) are read.")
        case .unknown: throw LSBackupError.format("Unknown file format: a .lsbackup file is a JSON document that starts with '{'.")
        }
        let json: JSONValue
        do { json = try StrictJSON.parse(data, maximumBytes: maximumBytes) } catch { throw LSBackupError.format("The backup is not valid JSON: \(error)") }
        var reader = LSBackupReader()
        let document = try reader.document(json)
        let report = LSBackupReport(
            findings: reader.findings.items, sourceRuleCount: document.rules.count, carriedRuleCount: document.rules.count, omittedRuleCount: 0,
            versionMismatch: reader.versionMismatch)
        return (document, report)
    }

    /// Reads a backup and maps it to the clone's model. The report merges the reader's and the mapper's findings.
    public static func `import`(_ data: Data, options: LSBackupImportOptions = LSBackupImportOptions()) throws -> LSBackupImportResult {
        let (document, readReport) = try decode(data)
        return try map(document, readerReport: readReport, options: options)
    }

    public static func map(_ document: LSBackupDocument, readerReport: LSBackupReport? = nil, options: LSBackupImportOptions = LSBackupImportOptions()) throws
        -> LSBackupImportResult
    {
        var importer = LSBackupImporter(document: document, options: options)
        var findings = LSBackupFindings()
        for finding in readerReport?.findings ?? [] { findings.add(finding) }
        importer.findings = findings
        let result = try importer.run(versionMismatch: readerReport?.versionMismatch)
        if options.failOnLoss, result.report.hasLoss { throw LSBackupError.lossy(result.report.lossFindings) }
        return result
    }

    /// Maps the clone's model to a backup document and serialises it (pretty printed, sorted keys, unescaped slashes, ISO 8601 dates).
    public static func export(_ configuration: Configuration, options: LSBackupExportOptions = LSBackupExportOptions()) throws -> LSBackupExportResult {
        var exporter = LSBackupExporter(configuration: configuration, options: options)
        let (document, report) = try exporter.run()
        if options.failOnLoss, report.hasLoss { throw LSBackupError.lossy(report.lossFindings) }
        return LSBackupExportResult(document: document, data: try encode(document), report: report)
    }

    /// The vendor writer's settings: `[.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]`, dates as ISO 8601.
    public static func encode(_ document: LSBackupDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    /// Users in a backup with their rule counts (`restore-model --list`): the records of `users` plus every owner found in a rule.
    public static func users(in document: LSBackupDocument) -> [LSBackupUserSummary] {
        var counts: [Int: Int] = [:]
        for rule in document.rules { if let uid = rule.uid { counts[uid, default: 0] += 1 } }
        var summaries: [Int: LSBackupUserSummary] = [:]
        for user in document.users {
            summaries[user.uid] = LSBackupUserSummary(uid: user.uid, name: user.name, fullName: user.fullName, ruleCount: counts[user.uid] ?? 0)
        }
        for (uid, count) in counts where summaries[uid] == nil { summaries[uid] = LSBackupUserSummary(uid: uid, name: nil, fullName: nil, ruleCount: count) }
        return summaries.values.sorted { $0.uid < $1.uid }
    }
}

extension JSONValue {
    /// Parses strict JSON (duplicate keys, comments and trailing commas are errors).
    public init(parsing data: Data) throws { self = try StrictJSON.parse(data, maximumBytes: LSBackup.maximumBytes) }
    /// Deterministic, sorted-key JSON text as UTF-8, suitable for handing a value to another JSON implementation.
    public var jsonData: Data { Data(serialized().utf8) }
}
