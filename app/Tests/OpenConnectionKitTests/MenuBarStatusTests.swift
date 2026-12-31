import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The face of the octopus in the menu bar: what is most urgent wins.
struct MenuBarStatusTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func status(
        filter: Bool = true, protection: ProtectionState? = nil, warning: Bool = true, pending: Bool = false, mode: OperationMode = .interactive,
        silentSymbol: Bool = true, flash: Bool = true,
        denied: TimeInterval? = nil
    ) -> MenuBarStatus {
        MenuBarStatus(
            protection: protection ?? (filter ? .protected : .off), inactivityWarning: warning, hasPendingAlert: pending, operationMode: mode,
            silentModeSymbol: silentSymbol,
            flashOnBlocked: flash, lastDeniedAt: denied.map { now.addingTimeInterval(-$0) }, now: now)
    }

    @Test("the face says the most urgent thing")
    func faceSaysTheMostUrgentThing() {
        #expect(status().face == Octopus.Pose(eyes: .awake))
        #expect(status(filter: false).face == Octopus.Pose(eyes: .crossed, isUnlocked: true))
        #expect(status(pending: true).face.eyes == .asking)
        for broken in [ProtectionState.noService, .filterMissing] {
            #expect(status(protection: broken, warning: false, pending: true).face.eyes == .alarmed, "nothing is filtered: that comes first")
            #expect(status(protection: broken).accessibilityDescription.contains(broken.title))
        }
        #expect(status(protection: .notSetUp).face == status(filter: false).face, "nothing is wrong, and nothing is checked")
        #expect(status(protection: .notSetUp).accessibilityDescription == "OpenConnection, Not Set Up")
        #expect(status(filter: false, pending: true).face.eyes == .crossed, "a filter that is off outranks a waiting question")
        #expect(status(mode: .silentAllow).face.eyes == .smiling)
        #expect(status(mode: .silentDeny).face.eyes == .frowning)
        #expect(status(mode: .silentDeny, silentSymbol: false).face.eyes == .awake, "the setting turns the faces of the silent modes off")
        #expect(status(protection: .namesUnchecked).face.eyes == .winking, "half of it works")
        #expect(status(protection: .namesUnchecked).accessibilityDescription == "OpenConnection, Partly Protected")
        #expect(status(protection: .namesUnchecked, pending: true).face.eyes == .asking)
        #expect(status(pending: true, mode: .silentAllow, denied: 1).face.eyes == .asking, "a question outranks the mode and a denial")
    }

    @Test("everything blocked has flat eyes, also over a waiting question and a filter that is off, but not over a broken one")
    func everythingBlockedHasFlatEyes() {
        func blocked(_ protection: ProtectionState, pending: Bool = false) -> MenuBarStatus {
            MenuBarStatus(
                protection: protection, inactivityWarning: true, hasPendingAlert: pending, operationMode: .interactive, silentModeSymbol: true,
                flashOnBlocked: true, lastDeniedAt: now, now: now, everythingBlocked: true)
        }
        for status in [blocked(.protected), blocked(.protected, pending: true), blocked(.off)] {
            #expect(status.face == Octopus.Pose(eyes: .flat), "the service blocks everything whether the filter is on or off")
            #expect(!status.isWarning)
        }
        #expect(blocked(.noService).face.eyes == .alarmed)
    }

    @Test("a denial shows for ten seconds")
    func denialShowsForTenSeconds() {
        #expect(status(denied: 0).face.eyes == .squinting)
        #expect(status(denied: 9.9).face.eyes == .squinting)
        #expect(status(denied: 10).face.eyes == .awake, "ten seconds is over")
        #expect(status(flash: false, denied: 1).face.eyes == .awake, "the setting turns it off")
        #expect(status(mode: .silentDeny, denied: 1).face.eyes == .squinting)
    }

    @Test("it turns red when nothing is checked, and for a filter that is off only when wanted")
    func turnsRedWhenNothingIsChecked() {
        #expect(status(filter: false).isWarning)
        #expect(!status(filter: false, warning: false).isWarning)
        #expect(status(protection: .noService, warning: false).isWarning)
        #expect(!status().isWarning && !status(pending: true).isWarning && !status(denied: 1).isWarning && !status(protection: .starting).isWarning)
    }

    @Test("a screen reader hears what the item says")
    func screenReaderHearsWhatTheItemSays() {
        #expect(status(filter: false).accessibilityDescription == "OpenConnection, Protection is off")
        #expect(status(pending: true).accessibilityDescription == "OpenConnection, a question is waiting")
        #expect(status(mode: .silentAllow).accessibilityDescription == "OpenConnection, Allow Apps Without a Rule")
        #expect(status().accessibilityDescription == "OpenConnection, Ask About Apps Without a Rule")
    }
}
