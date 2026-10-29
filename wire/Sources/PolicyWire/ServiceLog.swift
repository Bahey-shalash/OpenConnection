import Foundation
import os

// Unified logging for the service, the daemon host and the system extensions (27 October 2026). Original design. It sits in
// the wire package because the categories and levels are part of the agent contract and the extensions log without the service.
//
// One subsystem, a fixed set of categories, a verbosity per category that an administrator can change at run time
// (`AgentRPC.logCategories` / `setLogCategory`). Rules for what may be logged:
//  - the message text is public and must never contain a secret, a key, a token, an audit token, DNS payload or a URL
//    with credentials. Use `LogRedaction.url` for any URL.
//  - anything that identifies what a person did (process path, remote address, host name, rule contents) goes in the
//    `detail` argument, which is logged `.private` (redacted in the unified log unless the machine is set up to show it).
//  - the default level is `notice`: decisions are not logged one by one unless a person asks for `info` or `debug`.

public enum LogCategory: String, Codable, CaseIterable, Sendable {
    case policy, prompts, dns, filter, subscriptions, statistics, config, ipc
}

/// Ordered from quiet to loud. A message is written when its level is at most the category's level.
public enum LogLevel: String, Codable, CaseIterable, Sendable, Comparable {
    case off, error, notice, info, debug
    var rank: Int {
        switch self {
        case .off: 0
        case .error: 1
        case .notice: 2
        case .info: 3
        case .debug: 4
        }
    }
    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rank < rhs.rank }
}

public struct LogCategoryInfo: Codable, Equatable, Sendable {
    public var name: String
    public var level: LogLevel
    public var subsystem: String
    public init(name: String, level: LogLevel, subsystem: String) {
        self.name = name
        self.level = level
        self.subsystem = subsystem
    }
}
/// `setLogCategory(payload:)`. `name` is a `LogCategory` raw value, or `"*"` for every category.
public struct LogCategoryChange: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var name: String
    public var level: LogLevel
    public init(name: String, level: LogLevel) {
        self.name = name
        self.level = level
    }
}

public enum LogRedaction {
    /// Scheme, host and port only. User info, path, query and fragment are dropped (they can carry credentials or tokens).
    public static func url(_ text: String) -> String {
        guard let components = URLComponents(string: text), let scheme = components.scheme, let host = components.host else { return "<url>" }
        return scheme + "://" + host + (components.port.map { ":\($0)" } ?? "")
    }
}

public final class ServiceLog: @unchecked Sendable {
    public static let subsystem = ServiceNames.logSubsystem
    public static let shared = ServiceLog()

    public typealias Sink = @Sendable (LogCategory, LogLevel, String, String?) -> Void
    private let lock = NSLock()
    private var levels: [LogCategory: LogLevel]
    private var loggers: [LogCategory: Logger] = [:]
    private var sink: Sink?
    public static let defaultLevel = LogLevel.notice

    public init(subsystem: String = ServiceLog.subsystem) {
        levels = Dictionary(uniqueKeysWithValues: LogCategory.allCases.map { ($0, Self.defaultLevel) })
        for category in LogCategory.allCases { loggers[category] = Logger(subsystem: subsystem, category: category.rawValue) }
        self.subsystem = subsystem
    }
    public let subsystem: String

    /// Tests observe what would be written. Production leaves it nil.
    public func setSink(_ sink: Sink?) {
        lock.lock()
        self.sink = sink
        lock.unlock()
    }

    public func level(of category: LogCategory) -> LogLevel {
        lock.lock()
        defer { lock.unlock() }
        return levels[category] ?? Self.defaultLevel
    }
    public func setLevel(_ level: LogLevel, for category: LogCategory) {
        lock.lock()
        levels[category] = level
        lock.unlock()
    }
    public func isEnabled(_ category: LogCategory, _ level: LogLevel) -> Bool { level != .off && level <= self.level(of: category) }
    public func categories() -> [LogCategoryInfo] {
        lock.lock()
        defer { lock.unlock() }
        return LogCategory.allCases.map { LogCategoryInfo(name: $0.rawValue, level: levels[$0] ?? Self.defaultLevel, subsystem: subsystem) }
    }
    /// Applies a change from an administrator. Throws for an unknown name.
    @discardableResult
    public func apply(_ change: LogCategoryChange) throws -> [LogCategoryInfo] {
        if change.name == "*" {
            for category in LogCategory.allCases { setLevel(change.level, for: category) }
        } else if let category = LogCategory(rawValue: change.name) {
            setLevel(change.level, for: category)
        } else {
            throw ServiceReplyError.invalid("Unknown log category")
        }
        return categories()
    }

    public func log(_ category: LogCategory, _ level: LogLevel, _ message: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        guard isEnabled(category, level) else { return }
        let text = message()
        let extra = detail()
        lock.lock()
        let logger = loggers[category]
        let observer = sink
        lock.unlock()
        observer?(category, level, text, extra)
        guard let logger else { return }
        switch (level, extra) {
        case (.error, let extra?): logger.error("\(text, privacy: .public) \(extra, privacy: .private)")
        case (.error, nil): logger.error("\(text, privacy: .public)")
        case (.notice, let extra?): logger.notice("\(text, privacy: .public) \(extra, privacy: .private)")
        case (.notice, nil): logger.notice("\(text, privacy: .public)")
        case (.info, let extra?): logger.info("\(text, privacy: .public) \(extra, privacy: .private)")
        case (.info, nil): logger.info("\(text, privacy: .public)")
        default:
            if let extra { logger.debug("\(text, privacy: .public) \(extra, privacy: .private)") } else { logger.debug("\(text, privacy: .public)") }
        }
    }
    public func error(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) { log(c, .error, m(), detail: detail()) }
    public func notice(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) { log(c, .notice, m(), detail: detail()) }
    public func info(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) { log(c, .info, m(), detail: detail()) }
    public func debug(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) { log(c, .debug, m(), detail: detail()) }
}

/// Short call-site spelling: `Log.notice(.config, "...")`.
public enum Log {
    public static func error(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        ServiceLog.shared.error(c, m(), detail: detail())
    }
    public static func notice(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        ServiceLog.shared.notice(c, m(), detail: detail())
    }
    public static func info(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        ServiceLog.shared.info(c, m(), detail: detail())
    }
    public static func debug(_ c: LogCategory, _ m: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        ServiceLog.shared.debug(c, m(), detail: detail())
    }
}
