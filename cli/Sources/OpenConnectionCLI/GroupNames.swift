import Foundation
import PolicyCore

/// The names of rule groups and blocklists as the app shows them. The app keeps a group's name in the settings (`groups.<id>.name`),
/// where it can be renamed without a new configuration revision. A name on the group itself, from an imported file, counts only without one there.
struct GroupNames {
    private let named: [String: String]

    init(settings: Data, groups: [RuleGroup]) throws {
        let settings = settings.isEmpty ? JSONValue.object([:]) : try JSONValue.parse(settings)
        named = groups.reduce(into: [:]) { names, group in
            names[group.id] = group.name
            if case .string(let name)? = settings.lookup("groups.\(group.id).name"), !name.isEmpty { names[group.id] = name }
        }
    }
    static func load(from service: any ServiceAPI, for groups: [RuleGroup]) async throws -> GroupNames {
        try GroupNames(settings: try await service.settings().data, groups: groups)
    }

    subscript(id: String) -> String? { named[id] }
    /// The name, or the ID of a group without one.
    func title(_ id: String) -> String { named[id] ?? id }
}
