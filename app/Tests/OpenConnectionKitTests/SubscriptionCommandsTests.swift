import PolicyWire
import Testing

@testable import OpenConnectionKit

/// What the list page does when a command changes an online list: its message, and the list being busy while it works.
@MainActor struct SubscriptionCommandsTests {
    @Test("a command that fails leaves its error at its own list, and one that works clears it")
    func commandThatFailsLeavesItsErrorAtItsList() async {
        let commands = SubscriptionCommands()
        var busyDuring = false
        await commands.run("a") {
            busyDuring = commands.isBusy("a")
            throw StoreError.invalid("nope")
        }
        #expect(busyDuring)
        #expect(!commands.isBusy("a"))
        #expect(commands.results["a"]?.failed == true)
        #expect(commands.results["b"] == nil)
        await commands.run("a") {}
        #expect(commands.results["a"] == nil)
    }

    @Test("Update Now keeps the list busy and shows what the service answered")
    func updateNowKeepsTheListBusyAndShowsWhatTheServiceAnswered() async throws {
        let commands = SubscriptionCommands()
        let list = SubscriptionPresentationFakes.info(.upToDate)
        var busyDuring = false
        await commands.update("a") {
            busyDuring = commands.isBusy("a")
            return SubscriptionUpdateResult(info: list, outcome: .notModified, applied: false)
        }
        #expect(busyDuring)
        #expect(!commands.isBusy("a"), "busy ends with the update")
        #expect(commands.results["a"] == CommandOutcome(text: "Already up to date.", failed: false))
        await commands.update("a") { throw StoreError.invalid("offline") }
        #expect(!commands.isBusy("a"), "busy ends when the update fails too")
        #expect(commands.results["a"]?.failed == true)
        #expect(commands.results["a"]?.text.contains("offline") == true)
    }
}
