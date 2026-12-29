import Foundation

/// A rule as an explanation names it: which one, what it does, and the list or group it came from.
public struct ExplainedRule: Codable, Equatable, Sendable {
    public var ruleID: String
    public var action: Action
    public var groupID: String?
    public var groupName: String?
    public var isBlocklist: Bool
    /// The rule's destination as written, for example the entry of a blocklist; nil for a rule about every destination.
    public var destination: String?
    public init(ruleID: String, action: Action, groupID: String? = nil, groupName: String? = nil, isBlocklist: Bool = false, destination: String? = nil) {
        self.ruleID = ruleID
        self.action = action
        self.groupID = groupID
        self.groupName = groupName
        self.isBlocklist = isBlocklist
        self.destination = destination
    }
}

/// An exception that takes a blocklist's match for the name away right now.
public struct ExplainedException: Codable, Equatable, Sendable {
    public var groupID: String
    public var groupName: String?
    public var exception: ListException
    public init(groupID: String, groupName: String? = nil, exception: ListException) {
        self.groupID = groupID
        self.groupName = groupName
        self.exception = exception
    }
}

/// What an evaluation leaves out to tell what would happen without it: one rule, or the whole blocklist it belongs to.
public struct RuleOmission: Equatable, Sendable {
    let ruleID: String
    let listID: String?
    public init(of rule: ExplainedRule) {
        ruleID = rule.ruleID
        listID = rule.isBlocklist ? rule.groupID : nil
    }
    func covers(ruleID: String, groupID: String?) -> Bool { ruleID == self.ruleID || (listID != nil && listID == groupID) }
}

extension PolicyEngine {
    /// The decision `evaluate` gives for `flow` now, without recording it or using a once-rule up.
    public func preview(_ flow: Flow, leavingOut omission: RuleOmission? = nil) -> Decision { decide(flow, leavingOut: omission).decision }

    public func explain(ruleID: String) -> ExplainedRule? {
        guard let position = compiled.positions[ruleID] else { return nil }
        let rule = compiled.policy.rules[position]
        let group = rule.groupID.flatMap { compiled.groups[$0] }
        let values = rule.destination?.allValues ?? []
        return ExplainedRule(
            ruleID: rule.id, action: rule.action, groupID: rule.groupID, groupName: group?.name, isBlocklist: group?.isBlocklist == true,
            destination: values.isEmpty ? rule.destination.flatMap { $0.kind == .any ? nil : $0.kind.rawValue } : values.joined(separator: ", "))
    }

    /// The exceptions that hold for `name` at `now`, whether or not the list has an entry for it.
    public func exceptions(for name: String, at now: Date) -> [ExplainedException] {
        let normalized = RuleMatcher.normalize(name, trailingDot: compiled.options.trailingDot)
        return compiled.exceptions.entries(for: normalized, at: now).map {
            ExplainedException(groupID: $0.groupID, groupName: compiled.groups[$0.groupID]?.name, exception: $0.exception)
        }
    }
}
