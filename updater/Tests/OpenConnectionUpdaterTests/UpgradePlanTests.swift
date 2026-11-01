import Testing

@testable import OpenConnectionUpdater

/// The order in which an upgrade touches the components.
struct UpgradePlanTests {
    @Test("the extension is replaced before the daemon, and the app relaunches last")
    func ordersExtensionBeforeDaemonBeforeRelaunch() throws {
        let order = UpgradePlan.steps.map(\.component)
        let ext = try #require(order.firstIndex(of: .systemExtension))
        let daemon = try #require(order.lastIndex(of: .daemon))
        let relaunch = try #require(order.lastIndex(of: .app))
        #expect(ext < daemon)
        #expect(daemon < relaunch)
        #expect(UpgradePlan.steps.map(\.order) == Array(1...UpgradePlan.steps.count))
    }
}
