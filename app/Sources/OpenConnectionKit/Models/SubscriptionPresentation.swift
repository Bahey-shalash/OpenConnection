import Foundation
import Observation
import PolicyWire

/// How the state of an online list reads: its colour, the facts of its card and the status line above a group's rules.
enum SubscriptionPresentation {
    /// How the badge of a list is tinted: a list that keeps failing is red, one that is up to date green, any other quiet.
    enum Tone: Equatable { case failing, healthy, quiet }

    static func tone(_ info: SubscriptionInfo) -> Tone { info.phase == .failing ? .failing : info.phase == .upToDate ? .healthy : .quiet }

    /// "1,204", or "1,204, 5 lines rejected" when the parser dropped lines.
    static func rulesText(_ info: SubscriptionInfo) -> String {
        info.ruleCount.formatted() + (info.rejectedLineCount > 0 ? ", " + tr("%lld lines rejected", count: info.rejectedLineCount) : "")
    }
    static func lastSuccessText(_ info: SubscriptionInfo) -> String {
        info.lastSuccess.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("Never")
    }
    /// When the list is fetched next: at its due time, only when asked, or never while it is off.
    static func nextUpdateText(_ info: SubscriptionInfo) -> String {
        guard info.descriptor.active else { return tr("Not scheduled") }
        return info.nextDue.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? tr("When you choose Update Now")
    }
    /// A schedule that is not one of the offered intervals, in whole hours.
    static func customIntervalText(seconds: Double) -> String { tr("Every %lld hours", count: Int(seconds / 3600)) }
    /// "Up to date · 120 rules · updated 2 hours ago".
    static func statusLine(_ info: SubscriptionInfo) -> String {
        let base = tr("%@ · %@", SubscriptionText.phase(info), tr("%lld rules", count: info.ruleCount))
        return info.lastSuccess.map { tr("%@ · updated %@", base, $0.formatted(.relative(presentation: .named))) } ?? base
    }
    /// The header's count: "3 lists from the web".
    static func listCountText(_ count: Int) -> String { tr("%lld lists from the web", count: count) }
}

extension SubscriptionInfo {
    /// Why the last update failed, in the person's language.
    var shownError: String? { lastError.map(ListFailureText.shown) }
}

/// Why an online list could not be updated. The service keeps the reason as an English sentence. One this table does not know is shown as it came.
enum ListFailureText {
    /// The service's sentences, with `%@` where a number, a name or an address stands. The special ones come before the general ones.
    static let sentences = [
        "The list address is not a usable https address: %@",
        "Redirect refused, because it did not lead to a secure (https) address: %@",
        "The server sent too many redirects",
        "The download exceeds %@ bytes, the largest list that can be read",
        "The server answered with HTTP status %@ (access refused)",
        "The server answered with HTTP status %@ (there is no list at this address)",
        "The server answered with HTTP status %@ (the server is asked too often)",
        "The server answered with HTTP status %@ (the server has a problem)",
        "The server answered with HTTP status %@",
        "The server did not answer in time",
        "Not a usable list: the server calls it %@, not a list",
        "Not a usable list: it is binary data",
        "Not a usable list: it is empty",
        "Not a usable list: it is a web page, not a list",
        "Not a usable list: %@",
        "The server said the list had not changed, although no earlier version was named",
        "The download was cut off: %@ of %@ bytes arrived",
        "The new version has only %@ entries, down from %@, so the old one was kept. Update Without Cache (--force) accepts it",
        "This Mac was not connected to the internet (%@)",
        "The server's name could not be found (%@)",
        "No connection to the server could be made (%@)",
        "The connection broke before the whole answer arrived (%@)",
        "No secure connection to the server could be made (%@)",
        "The server could not be reached (%@)",
        "The result of the last update could not be saved (%@). The list is downloaded again later"
    ]

    static func shown(_ reason: String) -> String {
        for sentence in sentences {
            if let values = values(in: reason, of: sentence) { return String(format: tr(sentence), arguments: values) }
        }
        return reason
    }
    /// What stands in `reason` where the sentence has `%@`; nil when the words around it are others.
    private static func values(in reason: String, of sentence: String) -> [String]? {
        let words = sentence.components(separatedBy: "%@")
        guard words.count > 1 else { return reason == sentence ? [] : nil }
        guard let last = words.last, reason.hasPrefix(words[0]), reason.hasSuffix(last) else { return nil }
        var rest = reason.dropFirst(words[0].count)
        var values: [String] = []
        for word in words.dropFirst().dropLast() {
            guard let found = rest.range(of: word) else { return nil }
            values.append(String(rest[..<found.lowerBound]))
            rest = rest[found.upperBound...]
        }
        return rest.count < last.count ? nil : values + [String(rest.dropLast(last.count))]
    }
}

/// What a command said, to be shown where it was started.
struct CommandOutcome: Equatable, Sendable {
    let text: String
    let failed: Bool

    /// Whether it says no more than the problem that is shown beside it anyway.
    func repeats(_ problem: String?) -> Bool { failed && problem.map(text.contains) ?? false }
}

/// What a row said last. A row that is leaving is drawn on while what it names is gone already, and would turn into "Unnamed List".
@MainActor final class RowMemory {
    private var said: [String: String] = [:]
    /// `look` while the thing is there, and after that what it said then.
    func text(_ key: String, isThere: Bool, _ look: () -> String) -> String {
        if !isThere, let last = said[key] { return last }
        let text = look()
        said[key] = text
        return text
    }
}

/// What the commands of the online lists are doing: which ones run, and what each said last. A command is filed under its list's ID, or
/// under the address for a list that is being added.
@MainActor @Observable final class SubscriptionCommands {
    private(set) var busy: Set<String> = []
    private(set) var results: [String: CommandOutcome] = [:]

    func isBusy(_ key: String) -> Bool { busy.contains(key) }

    /// Runs a change (add a list, switch it on or off, set its schedule, remove it). Only a failure says something.
    func run(_ key: String, _ work: () async throws -> Void) async {
        busy.insert(key)
        defer { busy.remove(key) }
        results[key] = nil
        do { try await work() } catch { results[key] = CommandOutcome(text: errorText(error), failed: true) }
    }
    /// Runs Update Now for one list, which stays busy meanwhile, and keeps the service's answer.
    func update(_ key: String, _ work: () async throws -> SubscriptionUpdateResult) async {
        busy.insert(key)
        defer { busy.remove(key) }
        results[key] = nil
        do {
            let r = try await work()
            let failed = r.outcome == .failed || (r.outcome == .updated && !r.applied)
            results[key] = CommandOutcome(text: SubscriptionText.outcome(r), failed: failed)
        } catch { results[key] = CommandOutcome(text: errorText(error), failed: true) }
    }
}
