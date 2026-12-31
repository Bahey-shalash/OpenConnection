import Foundation
import Observation

/// Whether Return, Escape and the letters answer the question. A question comes by itself, in front of whatever the person is doing, and a
/// Return meant for a message must not let an app through. So the plain keys count only once the person has turned to the question: with a
/// click into it, or by asking for it. Keys with Command or Option are never typed by accident and always count.
@MainActor @Observable public final class AlertKeyboard {
    public private(set) var answers = false
    func take() { if !answers { answers = true } }
    /// The question is gone, or the person went back to another app.
    func leave() { if answers { answers = false } }
}
