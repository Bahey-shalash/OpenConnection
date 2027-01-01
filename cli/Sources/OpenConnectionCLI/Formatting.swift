import Foundation
import PolicyCore
import AgentClient
import PolicyWire

public enum Format {
    public static func timestamp(_ date: Date, zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
    public static func timestamp(unix: Int64, zone: TimeZone) -> String { timestamp(Date(timeIntervalSince1970: TimeInterval(unix)), zone: zone) }
    /// The other side of a connection, with the way it went. One that came in names the port of this Mac, which is the one that says anything.
    static func target(_ other: String, port: UInt16?, incoming: Bool) -> String {
        guard incoming else { return "-> " + other + (port.flatMap { $0 == 0 ? nil : ":\($0)" } ?? "") }
        return "<- " + other + (port.flatMap { $0 == 0 ? nil : " on port \($0)" } ?? "")
    }
    /// Marks the row of a program that runs as root or under a service account, which an administrator sees among their own.
    static func systemAccount(_ userID: UInt32?) -> String { userID.flatMap { SystemAccounts.contains($0) ? "  user=\($0)" : nil } ?? "" }
    /// Parses `YYYY-MM-DD HH:MM:SS` (also with a `T` and a date alone) in `zone`.
    public static func parseDate(_ text: String, zone: TimeZone) throws -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.isLenient = false
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        // Fewer digits are read as written: `26` is the year 26.
        guard trimmed.prefix(while: \.isNumber).count == 4 else { throw CLIError.usage("cannot read date '\(text)'; use YYYY-MM-DD HH:MM:SS") }
        for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss"] {
            f.dateFormat = pattern
            if let d = f.date(from: trimmed) { return d }
        }
        // A date alone is read where every day has a midnight, then taken as the start of that day here: summer time that begins at
        // midnight leaves a day without one.
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = .gmt
        if let day = f.date(from: trimmed) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = 12
            calendar.timeZone = zone
            if let noon = calendar.date(from: parts) { return calendar.startOfDay(for: noon) }
        }
        throw CLIError.usage("cannot read date '\(text)'; use YYYY-MM-DD HH:MM:SS")
    }
    /// `<number>[s|m|h|d]`; a bare number counts minutes (minutes are the default unit of `log --last` in Little Snitch).
    public static func parseDuration(_ text: String) throws -> TimeInterval {
        var body = text.trimmingCharacters(in: .whitespaces)
        var unit: Double = 60
        if let last = body.last, "smhd".contains(last) {
            unit = ["s": 1, "m": 60, "h": 3600, "d": 86400][String(last)]!
            body.removeLast()
        }
        guard let n = Double(body), n.isFinite, n > 0, n * unit <= 3650 * 86400 else {
            throw CLIError.usage("cannot read time '\(text)'; use <number>[s|m|h|d]")
        }
        return n * unit
    }
    /// "1 rule", "2 rules". `many` is the plural where an s does not make it.
    static func count(_ number: some BinaryInteger, _ one: String, _ many: String? = nil) -> String {
        "\(number) \(number == 1 ? one : many ?? one + "s")"
    }
    /// "in=… out=…". Two question marks for something let through without a byte counted: macOS often reports no amount for a very short
    /// connection.
    static func amounts(in received: UInt64, out sent: UInt64, wasAllowed: Bool) -> String {
        wasAllowed && received == 0 && sent == 0 ? "in=? out=?" : "in=\(bytes(received)) out=\(bytes(sent))"
    }
    public static func bytes(_ n: UInt64) -> String {
        if n < 1024 { return "\(n) B" }
        var value = Double(n)
        var unit = ""
        for u in ["KiB", "MiB", "GiB", "TiB"] {
            value /= 1024
            unit = u
            if value < 1024 { break }
        }
        return String(format: "%.1f %@", value, unit)
    }
    /// Text from outside this tool (a program's path, a name) as it is safe to print within a line. A control character, or a mark that
    /// reorders the text, is shown as `?`: it could otherwise start a line of its own, erase one or drive the terminal.
    public static func printable(_ text: String) -> String {
        var safe = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let reorders = (0x2028...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            safe.append(reorders || scalar.properties.generalCategory == .control ? "?" : scalar)
        }
        return String(safe)
    }
    public static func table(_ header: [String], _ rows: [[String]]) -> String {
        let rows = rows.map { $0.map(printable) }
        var widths = header.map(\.count)
        for row in rows { for (i, cell) in row.enumerated() where i < widths.count { widths[i] = max(widths[i], cell.count) } }
        func line(_ cells: [String]) -> String {
            // Padded by the count the widths were taken with: `padding(toLength:)` counts code units and cuts a cell that has more of them.
            cells.enumerated().map { i, c in i == cells.count - 1 ? c : c + String(repeating: " ", count: widths[i] - c.count) }.joined(separator: "  ")
        }
        return ([line(header)] + rows.map(line)).joined(separator: "\n")
    }
    public static func json<T: Encodable>(_ value: T, pretty: Bool = true) throws -> String {
        let e = WireCoding.encoder
        e.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(value), as: UTF8.self)
    }

    /// Plain-language message for an error from the client or the service.
    public static func describe(_ error: any Error) -> String {
        if let cli = error as? CLIError { return cli.message }
        if let parse = error as? ParseError { return parse.description }
        if let client = error as? AgentClientError {
            switch client {
            case .service(let reply): return describe(reply)
            case .disconnected: return "the service closed the connection (is it running and does it accept this program?)"
            case .interrupted: return "the connection to the service was interrupted"
            case .timedOut: return "the service did not answer in time"
            case .malformedReply: return "the service sent a reply this program cannot read"
            case .oversizedReply: return "the service reply was too large (try a narrower query)"
            case .oversizedRequest: return "the change is too large to send in one step (split the lists)"
            case .unauthorizedReply: return "the service reply did not belong to this user"
            case .invalidConfiguration: return "invalid connection settings or request"
            case .invalidAction: return "invalid action"
            // Calls that hand over raw data, the history among them, leave a refusal as the service's own word.
            case .remote(let m): return describe(ServiceReplyError(wire: m))
            }
        }
        if let reply = error as? ServiceReplyError { return describe(reply) }
        return String(describing: error)
    }
    public static func describe(_ reply: ServiceReplyError) -> String {
        switch reply {
        case .revisionConflict(let current): "the configuration changed meanwhile (now revision \(current)); run the command again"
        case .invalid(let why): "the service refused the request: \(why.isEmpty ? "invalid" : why)"
        case .unauthorized: "not authorised for this operation (see: openconnection restrictions)"
        case .stopped: "the service is shutting down"
        case .stalePrompt: "the prompt is no longer pending"
        case .storageFailure: "the service could not save its data"
        case .unavailable: "the service does not provide this feature on this host"
        case .other(let m): "service error: \(m)"
        }
    }
}
