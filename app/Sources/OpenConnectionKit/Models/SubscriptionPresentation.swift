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
        "\(info.ruleCount)" + (info.rejectedLineCount > 0 ? ", " + tr("%lld lines rejected", count: info.rejectedLineCount) : "")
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

/// What the online lists page is doing: which lists are being updated and the last message. A command that fails leaves its error in the
/// message; one that works clears it; an update leaves what the service answered.
@MainActor @Observable final class SubscriptionCommands {
    private(set) var busy: Set<String> = []
    private(set) var message: String?

    func isBusy(_ info: SubscriptionInfo) -> Bool { busy.contains(info.descriptor.id) }
    func clearMessage() { message = nil }

    /// Runs a change (switch a list on or off, set its schedule, remove it).
    func run(_ work: () async throws -> Void) async {
        do {
            try await work()
            message = nil
        } catch { message = String(describing: error) }
    }
    /// Runs Update Now for one list, which stays busy meanwhile, and shows the service's answer.
    func update(_ info: SubscriptionInfo, _ work: () async throws -> SubscriptionUpdateResult) async {
        busy.insert(info.descriptor.id)
        defer { busy.remove(info.descriptor.id) }
        do { message = SubscriptionText.outcome(try await work()) } catch { message = String(describing: error) }
    }
}
