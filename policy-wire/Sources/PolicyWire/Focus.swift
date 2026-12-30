import Foundation

// What a person picked for a Focus in macOS' settings. macOS tells the app (`SetFocusFilterIntent`), and the app tells the service, which
// has no way to see a Focus itself.

/// What the Focus that is on asks for. The empty choice is what applies without one.
public struct FocusChoice: Codable, Equatable, Sendable {
    /// The profile to use. nil leaves the profile to the network and the settings.
    public var profileID: String?
    /// Refuse what would ask, and collect the questions until the Focus ends.
    public var holdsQuestions: Bool
    public init(profileID: String? = nil, holdsQuestions: Bool = false) {
        self.profileID = profileID
        self.holdsQuestions = holdsQuestions
    }
    public var isEmpty: Bool { profileID == nil && !holdsQuestions }
}

/// `setFocus(payload:)`: the caller's own user has this Focus now.
public struct FocusChange: Codable, Sendable {
    @RequestVersion public var version = WireVersion.agent
    public var choice: FocusChoice
    /// When macOS reported it, in seconds since 1970. A number, because the dates on the wire are whole seconds and two changes can follow
    /// each other faster. The service ignores a change that is not newer than the last one it took.
    public var at: TimeInterval
    public init(_ choice: FocusChoice, at: TimeInterval) {
        self.choice = choice
        self.at = at
    }
}

/// The reply of `setFocus` and `focusStatus`: what the service holds for the caller's user.
public struct FocusStatus: Codable, Equatable, Sendable {
    public var choice: FocusChoice
    /// The time of the last change the service took, as in `FocusChange`. nil when none ever arrived.
    public var changedAt: TimeInterval?
    /// Questions waiting for a review.
    public var heldQuestions: Int
    public init(choice: FocusChoice = FocusChoice(), changedAt: TimeInterval? = nil, heldQuestions: Int = 0) {
        self.choice = choice
        self.changedAt = changedAt
        self.heldQuestions = heldQuestions
    }
}
