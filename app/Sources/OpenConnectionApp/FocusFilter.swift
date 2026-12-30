import AppIntents
import OpenConnectionKit
import PolicyCore
import PolicyWire

/// What a person adds to a Focus in System Settings under Focus Filters. macOS keeps the choice, and runs this in the app when the Focus starts,
/// changes or ends; at the end every field has its default. It lives in the app target because Xcode reads App Intents from there.
struct FocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set Profile and Questions"
    static let description: IntentDescription? = IntentDescription(
        "Turns on a profile and lets questions wait while the Focus is on. A profile you choose yourself goes first.")

    @Parameter(title: "Profile", description: "Leave it empty to keep the profile as it is.") var profile: FocusProfile?
    @Parameter(
        title: "Let questions wait until the Focus ends", description: "What would ask is blocked, and you see the questions afterwards.", default: false)
    var holdsQuestions: Bool

    /// Set when the app starts, before macOS can call.
    @MainActor static var follower: FocusFollower?

    var displayRepresentation: DisplayRepresentation {
        switch (profile, holdsQuestions) {
        case (let profile?, true): DisplayRepresentation(title: "Profile “\(profile.name)”", subtitle: "Questions wait")
        case (let profile?, false): DisplayRepresentation(title: "Profile “\(profile.name)”")
        case (nil, true): DisplayRepresentation(title: "Questions wait")
        case (nil, false): DisplayRepresentation(title: "Changes nothing")
        }
    }
    var choice: FocusChoice { FocusChoice(profileID: profile?.id, holdsQuestions: holdsQuestions) }

    /// Running it again with the same choice changes nothing.
    func perform() async throws -> some IntentResult {
        await Self.follower?.changed(to: choice)
        return .result()
    }

    /// What macOS says is on now, for a start of the app that missed a change. nil when it does not say.
    @MainActor static func now() async -> FocusChoice? {
        do { return try await current.choice } catch SetFocusFilterIntentError.notFound { return FocusChoice() } catch { return nil }
    }
}

/// A profile as macOS' settings offer it.
struct FocusProfile: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Profile"
    static let defaultQuery = FocusProfileQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct FocusProfileQuery: EntityQuery {
    /// A profile that is gone is left out. Before the service answered nobody knows whether it is, so then it stays: the service looks again.
    func entities(for identifiers: [String]) async throws -> [FocusProfile] {
        let known = await profiles()
        return identifiers.compactMap { id in
            if let profile = known.all.first(where: { $0.id == id }) { return FocusProfile(id: id, name: profile.name) }
            return known.areCurrent ? nil : FocusProfile(id: id, name: tr("Profile"))
        }
    }
    func suggestedEntities() async throws -> [FocusProfile] { await profiles().all.map { FocusProfile(id: $0.id, name: $0.name) } }
    @MainActor private func profiles() async -> (all: [Profile], areCurrent: Bool) { await FocusFilter.follower?.profiles() ?? ([], false) }
}
