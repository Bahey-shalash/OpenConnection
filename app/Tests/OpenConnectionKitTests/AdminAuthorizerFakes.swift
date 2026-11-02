@testable import OpenConnectionKit

/// An authorizer that always gives the same answer.
struct FixedAuthorizer: AdminAuthorizing {
    let answer: Bool
    init(_ answer: Bool) { self.answer = answer }
    func authorize(reason: String) async -> Bool { answer }
}
