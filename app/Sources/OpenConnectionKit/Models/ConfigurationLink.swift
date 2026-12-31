import Foundation
import PolicyCore
import PolicyWire

/// What the repository asks of the link to the policy service. `ConfigurationMirror` is the app's; without a link the repository is local only.
@MainActor protocol ConfigurationLink: AnyObject {
    var isRemote: Bool { get }
    /// The connection dropped and is being re-established: edits are refused.
    var serviceAway: Bool { get }
    /// True while the link writes the service's state into the repository, so that nothing it writes is sent back.
    var isApplyingRemote: Bool { get }
    /// Mode in force according to the service, nil in local mode.
    var effectiveMode: OperationMode? { get }
    /// True when the service sent only part of its blocklists, so a whole configuration cannot be replaced.
    var holdsPartialBlocklists: Bool { get }
    func isPartial(blocklist groupID: String) -> Bool
    /// The blocklists the service itself has left out until they are updated or the Mac restarts. Their groups look empty.
    var pausedLists: Set<String> { get }
    /// How many entries of the list the service holds and this app has not loaded.
    func entriesNotLoaded(in groupID: String) -> Int?
    /// Queues operations for the service. Local mode ignores them. `before` is what the app had written down before the edit, which comes back when the
    /// service refuses it.
    func send(_ operations: [ConfigurationOperation], since before: RuleRepository.Notes?)
    /// The operation mode was set here: the one that holds while no profile is on.
    func modeChanged(to mode: OperationMode)
    /// The profile that is on got another mode here.
    func activeProfileModeChanged(to mode: OperationMode)
    /// The active profile was chosen here.
    func requestActiveProfile(_ id: String?)
    /// Settings or metadata changed here while the service holds them.
    func localStateChanged()
}
