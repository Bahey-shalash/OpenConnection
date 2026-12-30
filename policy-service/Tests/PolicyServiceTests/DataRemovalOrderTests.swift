import PortsTestSupport
import Testing

@testable import PolicyService

struct DataRemovalOrderTests {
    @Test("the order holds for a minute and no longer, so a service stopped later keeps its data")
    func theOrderHoldsForAMinute() {
        let clock = ManualClock()
        let order = DataRemovalOrder(clock: clock)
        #expect(!order.stands, "nothing is deleted unasked")
        order.give()
        clock.advance(by: DataRemovalOrder.lasts - 1)
        #expect(order.stands)
        clock.advance(by: 1)
        #expect(!order.stands)
        order.give()
        #expect(order.stands, "a second uninstall can give it again")
    }

    @Test("an order that was taken back deletes nothing")
    func anOrderThatWasTakenBackDeletesNothing() {
        let order = DataRemovalOrder(clock: ManualClock())
        order.give()
        order.takeBack()
        #expect(!order.stands)
    }
}
