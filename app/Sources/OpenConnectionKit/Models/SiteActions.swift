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
    /// The connections the menu was opened on; none where only a name is at hand.
    public var connections: [MonitorConnection]
    public init(host: String, app: String? = nil, ruleID: String? = nil, level: MonitorLevel = .host, connections: [MonitorConnection] = []) {
        self.host = host
        self.app = app
        self.ruleID = ruleID
        self.level = level
        self.connections = connections
    }
}

extension SiteTarget {
    /// The sites of these connections, each app and site once and in their order. The connections go with them: what decides can be the address,
    /// the port or the account behind a name.
    static func sites(of connections: [MonitorConnection]) -> [SiteTarget] {
        var (targets, places): ([SiteTarget], [String: Int]) = ([], [:])
        for connection in connections {
            let key = connection.processPath + "\u{1f}" + connection.displayHost
            if let i = places[key] {
                targets[i].connections.append(connection)
            } else {
                places[key] = targets.count
                targets.append(
                    SiteTarget(host: connection.displayHost, app: connection.processPath, ruleID: connection.ruleID, connections: [connection]))
            }
        }
        return targets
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

    /// `.fiveMinutes` or `.permanent`: for the app where one is known, else for every app. Says whether it holds as said.
    @discardableResult func allow(_ targets: [SiteTarget], for duration: VerdictDuration) -> Bool {
        let targets = targets.filter(isAllowable)
        guard let first = targets.first else { return false }
        let said = targets.count == 1 ? MonitorActions.said(.allow, first.host, duration) : tr("%lld sites are allowed", count: targets.count)
        return perform(tr("Allow"), saying: said) {
            targets.map { target in
                // A list holds for every app, and without an app nothing but the lists' word can be taken away. A listed site that was left out
                // before has its exception renewed rather than be given a rule beside it.
                let request = request(.allow, target, duration)
                let isLeftOut = repository.siteAccess(of: target.host, blockedBy: target.ruleID) == .allowed && verdicts.isNamedByList(request)
                let listed = target.app == nil || (isListed(target) || isLeftOut) && !IPAddressSyntax.isValid(target.host)
                return listed ? verdicts.allowListed(request) : verdicts.apply(request)
            }
        }
    }
    @discardableResult func blockForApp(_ targets: [SiteTarget]) -> Bool {
        guard let first = targets.first else { return false }
        let said =
            targets.count == 1
            ? String(format: tr("Blocked %@ for %@."), first.host, AppName.of(first.app ?? ""))
            : String(format: tr("Blocked %d sites for their apps."), targets.count)
        return perform(tr("Block for This App"), saying: said) {
            targets.filter { $0.app != nil }.map { verdicts.apply(request(.deny, $0, .permanent)) }
        }
    }
    /// Exactly the sites named, with what is under them, never the domain above.
    @discardableResult func blockEveryApp(_ targets: [SiteTarget]) -> Bool {
        let sites = Set(targets.map { SiteEntry.toBlock($0.host.lowercased()) }).sorted()
        guard let first = sites.first else { return false }
        let said = sites.count == 1 ? tr("%@ is blocked for every app", first) : tr("%lld sites are blocked for every app", count: sites.count)
        return perform(tr("Block for Every App"), saying: repository.saying(said, blocking: sites)) {
            try sites.map { site in
                let entry = try repository.blockSite(site)
                return verdicts.isBlockedForEveryApp(entry)
            }
        }
    }

    /// Runs the change as one step and says in the strip what did not hold. No alert repeats that later.
    private func perform(_ name: String, saying said: String, _ change: () throws -> [Bool]) -> Bool {
        do {
            verdicts.lastError = nil
            var problem: String?
            let held = try history.perform(name, saying: said) {
                try change().map { held in
                    if !held { problem = verdicts.lastError ?? problem }
                    return held
                }.allSatisfy { $0 }
            }
            verdicts.lastError = nil
            if let problem {
                // It can still take back what was saved.
                history.say(problem, offersUndo: history.said?.offersUndo ?? false)
            } else if history.said?.text != said {
                // Answered also when everything was that way already.
                history.say(said)
            }
            if !held { verdicts.forgetChoice() }
            return held
        } catch {
            history.say(errorText(error))
            verdicts.forgetChoice()
            return false
        }
    }
    private func request(_ action: Action, _ target: SiteTarget, _ duration: VerdictDuration) -> VerdictRequest {
        VerdictRequest(
            action: action, duration: duration, level: IPAddressSyntax.isValid(target.host) ? .address : target.level, title: target.host,
            program: target.app, connections: target.connections, isListed: isListed(target))
    }
}
