import Foundation
import PolicyCore

/// One site, as a menu acts on it: its name or address, and what is known about who connected to it.
public struct SiteTarget: Equatable, Sendable {
    public var host: String
    /// The program path of the app that connected, when it was one app.
    public var app: String?
    /// The rule or list entry that decided, when known.
    public var ruleID: String?
    /// `.domain` covers everything under the name, `.host` the name alone.
    public var level: MonitorLevel
    public init(host: String, app: String? = nil, ruleID: String? = nil, level: MonitorLevel = .host) {
        self.host = host
        self.app = app
        self.ruleID = ruleID
        self.level = level
    }
}

/// What "Allow" and the two "Block"s of `SiteMenu` do. Each is one step that can be taken back, and says in the strip what happened.
@MainActor struct SiteActions {
    let repository: RuleRepository
    let verdicts: TemporaryVerdicts
    let history: ChangeHistory

    /// A list holds for every app, so only an exception from the lists undoes it.
    private func isListed(_ target: SiteTarget) -> Bool {
        let byEntry = MonitorConnection(id: "site", processPath: "", remoteAddress: target.host, ruleID: target.ruleID, firstSeen: repository.now)
        return repository.isOnBlocklist(byEntry) || repository.siteAccess(of: target.host, blockedBy: target.ruleID) == .blocked
    }
    /// Whether "Allow" can change anything: without an app only the lists' word can be taken away, not a rule's.
    func canAllow(_ targets: [SiteTarget]) -> Bool {
        targets.contains { isAllowable($0) && ($0.app != nil || repository.siteAccess(of: $0.host, blockedBy: $0.ruleID) != .ownRule) }
    }
    /// A list's exception names a site. An address can only be given a rule, and that names the app.
    private func isAllowable(_ target: SiteTarget) -> Bool { target.app != nil || !IPAddressSyntax.isValid(target.host) }
    /// Whether a rule of the person's own is behind this site, for "Show Rule". An entry of a list is not one.
    func ownRule(_ target: SiteTarget) -> Bool {
        if repository.siteAccess(of: target.host, blockedBy: target.ruleID) == .ownRule { return true }
        guard let rule = target.ruleID.flatMap({ repository.rule($0) }) else { return false }
        return !repository.blocklists.contains { $0.id == rule.groupID }
    }

    /// `.fiveMinutes` or `.permanent`: for the app where one is known, else for every app.
    func allow(_ targets: [SiteTarget], for duration: VerdictDuration) {
        let targets = targets.filter(isAllowable)
        guard let first = targets.first else { return }
        let said = targets.count == 1 ? MonitorActions.said(.allow, first.host, duration) : tr("%lld sites are allowed", count: targets.count)
        perform(tr("Allow"), saying: said) {
            for target in targets {
                if target.app == nil || isListed(target) && !IPAddressSyntax.isValid(target.host) {
                    let end = duration == .permanent ? nil : repository.now.addingTimeInterval(TemporaryVerdicts.duration)
                    try repository.allowSite(target.host, includesSubdomains: target.level == .domain, until: end)
                } else if duration == .permanent, target.level != .domain {
                    give(.allow, target, duration: duration)
                } else {
                    try addRule(.allow, target, duration: duration)
                }
            }
        }
    }
    func blockForApp(_ targets: [SiteTarget]) {
        guard let first = targets.first else { return }
        let said =
            targets.count == 1
            ? String(format: tr("Blocked %@ for %@."), first.host, AppName.of(first.app ?? ""))
            : String(format: tr("Blocked %d sites for their apps."), targets.count)
        perform(tr("Block for This App"), saying: said) {
            for target in targets where target.app != nil {
                if target.level == .domain { try addRule(.deny, target, duration: .permanent) } else { give(.deny, target, duration: .permanent) }
            }
        }
    }
    /// Exactly the sites named, with what is under them, never the domain above.
    func blockEveryApp(_ targets: [SiteTarget]) {
        let sites = Set(targets.map { SiteEntry.toBlock($0.host.lowercased()) }).sorted()
        guard let first = sites.first else { return }
        let said = sites.count == 1 ? tr("%@ is blocked for every app", first) : tr("%lld sites are blocked for every app", count: sites.count)
        perform(tr("Block for Every App"), saying: repository.saying(said, blocking: sites)) { for site in sites { try repository.blockSite(site) } }
    }

    private func perform(_ name: String, saying said: String, _ change: () throws -> Void) {
        do {
            verdicts.lastError = nil
            try history.perform(name, saying: said, change)
            if let problem = verdicts.lastError {
                // The strip says what did not hold, and can still take back what was saved. No alert repeats it later.
                verdicts.lastError = nil
                history.say(problem, offersUndo: history.said?.offersUndo ?? false)
            } else if history.said?.text != said {
                // Answered also when everything was that way already.
                history.say(said)
            }
        } catch { history.say(errorText(error)) }
    }
    private func addRule(_ action: Action, _ target: SiteTarget, duration: VerdictDuration) throws {
        let level = IPAddressSyntax.isValid(target.host) ? .address : target.level
        // The new rule has to win over these. The row names the one that decided last, and right after a block no connection names that one yet.
        let place = Destination(level == .domain ? .domain : level == .address ? .ip : .host, target.host)
        let contrary = repository.rules.filter { $0.action != action && $0.destination == place && AppSubject.isSame($0.process?.path, target.app) }.map(\.id)
        let connections = ([target.ruleID] + contrary).map {
            MonitorConnection(id: "site", processPath: target.app ?? "", remoteAddress: target.host, ruleID: $0, firstSeen: repository.now)
        }
        _ = try repository.add(
            verdicts.rule(action: action, connections: connections, level: level, title: target.host, duration: duration), approved: true)
    }
    /// A verdict as the Map gives one: ranked so that it holds, in the place of what said otherwise. What does not hold is left in
    /// `verdicts.lastError`.
    private func give(_ action: Action, _ target: SiteTarget, duration: VerdictDuration) {
        let level: MonitorLevel = IPAddressSyntax.isValid(target.host) ? .address : target.level
        let site = MonitorConnection(id: "site", processPath: target.app ?? "", remoteAddress: target.host, firstSeen: repository.now)
        let problem = verdicts.lastError
        if verdicts.apply(action: action, connections: [site], level: level, title: target.host, duration: duration) { verdicts.lastError = problem }
    }
}
