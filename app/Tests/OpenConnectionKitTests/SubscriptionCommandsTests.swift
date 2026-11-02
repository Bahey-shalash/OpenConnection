import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What the list page does when a command changes an online list: its message, and the list being busy while it works.
@MainActor struct SubscriptionCommandsTests {
    @Test("a command that works clears the message and one that fails leaves its error")
    func commandThatWorksClearsTheMessageAndOneThatFailsLeavesItsError() async {
        let commands = SubscriptionCommands()
        await commands.run { throw StoreError.invalid("nope") }
        #expect(commands.message != nil)
        await commands.run {}
        #expect(commands.message == nil)
    }

    @Test("Update Now keeps the list busy and shows what the service answered")
    func updateNowKeepsTheListBusyAndShowsWhatTheServiceAnswered() async throws {
        let commands = SubscriptionCommands()
        let list = SubscriptionPresentationFakes.info(.upToDate)
        var busyDuring = false
        await commands.update(list) {
            busyDuring = commands.isBusy(list)
            return SubscriptionUpdateResult(info: list, outcome: .notModified, applied: false)
        }
        #expect(busyDuring)
        #expect(!commands.isBusy(list), "busy ends with the update")
        #expect(commands.message == "Already up to date.")
        await commands.update(list) { throw StoreError.invalid("offline") }
        #expect(!commands.isBusy(list), "busy ends when the update fails too")
        #expect(commands.message?.contains("offline") == true)
        commands.clearMessage()
        #expect(commands.message == nil)
    }
}
