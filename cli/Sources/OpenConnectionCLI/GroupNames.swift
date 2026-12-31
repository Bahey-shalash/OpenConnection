import Foundation
import PolicyCore

/// The names of rule groups and blocklists as the app shows them. The app keeps a group's name in the settings (`groups.<id>.name`),
/// where it can be renamed without a new configuration revision. A name on the group itself, from an imported file, counts only without one there.
struct GroupNames {
    private let named: [String: String]
    private let details: [String: String]

    init(settings: Data, groups: [RuleGroup]) throws {
        let settings = settings.isEmpty ? JSONValue.object([:]) : try JSONValue.parse(settings)
        named = groups.reduce(into: [:]) { names, group in
            names[group.id] = group.name
            if case .string(let name)? = settings.lookup("groups.\(group.id).name"), !name.isEmpty { names[group.id] = name }
        }
        details = groups.reduce(into: [:]) { details, group in
            if case .string(let text)? = settings.lookup("groups.\(group.id).details"), !text.isEmpty { details[group.id] = text }
        }
    }
    static func load(from service: any ServiceAPI, for groups: [RuleGroup]) async throws -> GroupNames {
        try GroupNames(settings: try await service.settings().data, groups: groups)
    }

    subscript(id: String) -> String? { named[id] }
    /// The group with the name and description the app shows, for a file that has room for them on the group only.
    func described(_ group: RuleGroup) -> RuleGroup {
        var group = group
        group.name = named[group.id]
        if let text = details[group.id] { group.descriptionText = text }
        return group
    }
    /// The name, or the ID of a group without one.
    func title(_ id: String) -> String { named[id] ?? id }
}
