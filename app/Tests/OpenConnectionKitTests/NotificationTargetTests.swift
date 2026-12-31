import Foundation
import Testing

@testable import OpenConnectionKit

/// A notification carries where its click goes, and says which earlier one it replaces.
struct NotificationTargetTests {
    @Test(
        "what a notification carries reads back as the same place",
        arguments: [
            NotificationTarget.question(), .question(UUID(), app: "/bin/curl"), .app(path: "/bin/curl"), .history(), .history(search: "curl"),
            .onlineLists, .profiles
        ])
    func userInfoReadsBack(target: NotificationTarget) {
        #expect(NotificationTarget(userInfo: target.userInfo) == target)
    }

    @Test("what another build or another sender wrote opens nothing")
    func unknownUserInfoIsNothing() {
        #expect(NotificationTarget(userInfo: [:]) == nil)
        #expect(NotificationTarget(userInfo: ["open": "somewhere"]) == nil)
        #expect(NotificationTarget(userInfo: ["open": "app"]) == nil)
    }

    @Test("a later notification about the same thing takes the place of the earlier one")
    func placeIsStable() {
        let id = UUID()
        let question = NotificationKind.connectionAlert.place(slot: nil, target: .question(id, app: "/bin/a"))
        #expect(question == NotificationSlot(identifier: "connectionAlert-question-\(id.uuidString)", thread: "connectionAlert-/bin/a"))
        #expect(NotificationKind.profileSwitch.place(slot: nil, target: nil).identifier == "profileSwitch")
        let list = NotificationKind.subscription.place(slot: NotificationSlot(identifier: "ads", thread: "lists"), target: nil)
        #expect(list == NotificationSlot(identifier: "subscription-ads", thread: "subscription-lists"))
    }

    @Test("every kind opens something when its sender says nothing", arguments: NotificationKind.allCases)
    func everyKindHasATarget(kind: NotificationKind) {
        #expect(NotificationTarget(userInfo: kind.target.userInfo) == kind.target)
    }
}
