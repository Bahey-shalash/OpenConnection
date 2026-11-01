import PolicyCore
import PortsTestSupport
import XCTest
@testable import OpenConnectionKit

/// What the launch does with the environment, the built-in lists and an unsigned build. Pinned before it moved out of the scene and the model.
@MainActor final class AppLaunchTests: XCTestCase {
    private final class RecordingActivator: SystemExtensionActivating {
        var activated: [ActivationComponent] = []
        func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ component: ActivationComponent) async -> ActivationState {
            activated.append(component)
            return .active
        }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll() async -> String { "" }
    }
    private var shipped: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("blocklists", isDirectory: true)
    }
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-app-launch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    func testLaunchRequestsTheActivationsTheEnvironmentNamesOnceAndNothingElse() async {
        let activator = RecordingActivator()
        let model = AppModel(activator: activator, notifier: RecordingNotifier())
        model.launchForTest(environment: ["OPENCONNECTION_ACTIVATE": "filterExtension,nonsense,dnsProxy"])
        await until("the requested activations ran") { activator.activated.count == 2 }
        XCTAssertEqual(activator.activated, [.filterExtension, .dnsProxy])
        XCTAssertTrue(model.backgroundTasksRunning)
        XCTAssertTrue(model.store.rules.isEmpty, "no demonstration content without the switch")
        model.launchForTest(environment: ["OPENCONNECTION_ACTIVATE": "filterExtension"])
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(activator.activated, [.filterExtension, .dnsProxy], "a second launch call starts nothing")
    }

    func testLaunchFillsInTheDemonstrationOnlyWhenAsked() async {
        let model = AppModel(notifier: RecordingNotifier())
        model.launchForTest(environment: ["OPENCONNECTION_DEMO": "1"])
        await until("the demonstration content arrived") { model.profiles.profiles.count == 2 && !model.monitor.records.isEmpty }
        XCTAssertFalse(model.store.rules.isEmpty)
    }

    func testAnUnsignedBuildConnectsNothingAndHasNoServiceSetUp() {
        let model = AppModel(notifier: RecordingNotifier())
        model.start()
        XCTAssertFalse(model.service.configured)
        XCTAssertFalse(model.service.busy)
    }

    func testTheBuiltInListsInstallOnceAndADeletedListStaysDeleted() throws {
        let model = AppModel(notifier: RecordingNotifier())
        model.installBuiltInListsForTest(from: shipped)
        XCTAssertEqual(model.store.blocklists.count, BuiltInBlocklists.catalogue.count)
        XCTAssertTrue(model.store.settings.general.builtInBlocklistsInstalled)
        let first = try XCTUnwrap(model.store.blocklists.first)
        try model.store.deleteGroup(first.id, deleteRules: true)
        model.installBuiltInListsForTest(from: shipped)
        XCTAssertEqual(model.store.blocklists.count, BuiltInBlocklists.catalogue.count - 1, "a list the person deleted stays deleted")
    }

    func testTheBuiltInListsWaitWhileLockedOrAbsentAndSayWhenTheyFail() throws {
        let model = AppModel(notifier: RecordingNotifier())
        model.installBuiltInListsForTest(from: nil)
        model.installBuiltInListsForTest(from: folder)
        XCTAssertTrue(model.store.blocklists.isEmpty, "a build without the files installs nothing")
        XCTAssertFalse(model.store.settings.general.builtInBlocklistsInstalled)
        model.store.settings.security.allowRuleEditing = false
        model.installBuiltInListsForTest(from: shipped)
        XCTAssertTrue(model.store.blocklists.isEmpty, "the lock holds it back")
        XCTAssertFalse(model.store.settings.general.builtInBlocklistsInstalled)
        model.store.settings.security.allowRuleEditing = true
        try Data("example.com\n".utf8).write(to: folder.appendingPathComponent(BuiltInBlocklists.catalogue[0].id + ".txt"))
        model.installBuiltInListsForTest(from: folder)
        XCTAssertTrue(model.notice?.hasPrefix("The built-in telemetry blocklists could not be added:") == true, model.notice ?? "no notice")
        XCTAssertFalse(model.store.settings.general.builtInBlocklistsInstalled)
    }

    func testTheLiveGraphTakesItsPaneFromTheEnvironmentAndBuildsTheControllerOnlyOnRequest() async {
        setenv("OPENCONNECTION_STATE_DIR", folder.path, 1)
        setenv("OPENCONNECTION_SETTINGS_PANE", SettingsPane.dns.rawValue, 1)
        defer {
            unsetenv("OPENCONNECTION_STATE_DIR")
            unsetenv("OPENCONNECTION_SETTINGS_PANE")
        }
        var built = 0
        let activator = RecordingActivator()
        let model = AppModel.liveForTest(clock: ManualClock()) {
            built += 1
            return activator
        }
        XCTAssertEqual(model.settingsPane, .dns)
        XCTAssertFalse(model.backgroundTasksRunning, "building the graph starts nothing")
        XCTAssertEqual(built, 0)
        XCTAssertTrue(model.activation.hasDeferredController)
        await model.activation.activate(.filterExtension)
        XCTAssertEqual(built, 1)
        XCTAssertEqual(activator.activated, [.filterExtension])
    }
}
