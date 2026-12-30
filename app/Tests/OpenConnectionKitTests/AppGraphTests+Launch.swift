import PolicyCore
import PortsTestSupport
@testable import OpenConnectionKit
import Foundation
import Testing

/// What the launch does with the developer switches, the built-in lists and an unsigned build.
extension AppGraphTests {
    private final class RecordingActivator: SystemExtensionActivating {
        var activated: [ActivationComponent] = []
        func state(of component: ActivationComponent) -> ActivationState { .notInstalled }
        func activate(_ component: ActivationComponent) async -> ActivationState {
            activated.append(component)
            return .active
        }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .notInstalled }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
    }

    private var shipped: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("blocklists", isDirectory: true)
    }

    @Test("the launch requests the activations the switch names, once, and nothing else")
    func launchRequestsTheActivationsTheEnvironmentNamesOnceAndNothingElse() async {
        let activator = RecordingActivator()
        let model = AppGraph.testing(activator: activator, notifier: RecordingNotifier())
        model.launch(switches: DevelopmentSwitches(["OPENCONNECTION_ACTIVATE": "filterExtension,nonsense,dnsProxy"]))
        await until("the requested activations ran") { activator.activated.count == 2 }
        #expect(activator.activated == [.filterExtension, .dnsProxy])
        #expect(model.lifecycle.backgroundTasksRunning)
        #expect(model.store.rules.isEmpty, "no demonstration content without the switch")
        model.launch(switches: DevelopmentSwitches(["OPENCONNECTION_ACTIVATE": "filterExtension"]))
        for _ in 0..<20 { await Task.yield() }
        #expect(activator.activated == [.filterExtension, .dnsProxy], "a second launch call starts nothing")
    }

    @Test("the person opening the app gets the main window, a start at login gets none", arguments: [(false, ["main"]), (true, [])])
    func openingTheAppShowsTheMainWindowAndALoginDoesNot(atLogin: Bool, expected: [String]) {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        var opened: [String] = []
        model.launch(switches: DevelopmentSwitches([:]), atLogin: atLogin)
        #expect(opened.isEmpty, "the scenes are not there yet")
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == expected)
        model.navigator.attachWindows(open: { opened.append($0) }, dismiss: { _ in })
        #expect(opened == expected, "a window that attaches again opens nothing")
    }

    @Test("the launch fills in the demonstration only when asked")
    func launchFillsInTheDemonstrationOnlyWhenAsked() async {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.launch(switches: DevelopmentSwitches(["OPENCONNECTION_DEMO": "1"]))
        await until("the demonstration content arrived") { model.profiles.profiles.count == 2 && !model.monitor.records.isEmpty }
        #expect(!model.store.rules.isEmpty)
    }

    @Test("an unsigned build connects nothing and has no service set up")
    func unsignedBuildConnectsNothingAndHasNoServiceSetUp() {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.lifecycle.start()
        #expect(!model.service.configured)
        #expect(!model.service.busy)
    }

    @Test("the built-in lists install once and a deleted list stays deleted")
    func builtInListsInstallOnceAndADeletedListStaysDeleted() throws {
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.lifecycle.installBuiltInBlocklistsOnce(from: shipped)
        #expect(model.store.blocklists.count == BuiltInBlocklists.catalogue.count)
        #expect(model.store.settings.general.builtInBlocklistsInstalled)
        let first = try #require(model.store.blocklists.first)
        try model.store.repository.deleteGroup(first.id, deleteRules: true)
        model.lifecycle.installBuiltInBlocklistsOnce(from: shipped)
        #expect(model.store.blocklists.count == BuiltInBlocklists.catalogue.count - 1, "a list the person deleted stays deleted")
    }

    @Test("the built-in lists wait while locked or absent and say when they fail")
    func builtInListsWaitWhileLockedOrAbsentAndSayWhenTheyFail() throws {
        let folder = try scratch.directory()
        let model = AppGraph.testing(notifier: RecordingNotifier())
        model.lifecycle.installBuiltInBlocklistsOnce(from: nil)
        model.lifecycle.installBuiltInBlocklistsOnce(from: folder)
        #expect(model.store.blocklists.isEmpty, "a build without the files installs nothing")
        #expect(!model.store.settings.general.builtInBlocklistsInstalled)
        model.store.settings.security.allowRuleEditing = false
        model.lifecycle.installBuiltInBlocklistsOnce(from: shipped)
        #expect(model.store.blocklists.isEmpty, "the lock holds it back")
        #expect(!model.store.settings.general.builtInBlocklistsInstalled)
        model.store.settings.security.allowRuleEditing = true
        try Data("example.com\n".utf8).write(to: folder.appendingPathComponent(BuiltInBlocklists.catalogue[0].id + ".txt"))
        model.lifecycle.installBuiltInBlocklistsOnce(from: folder)
        #expect(model.controls.notice?.hasPrefix("The built-in telemetry blocklists could not be added:") == true, "\(model.controls.notice ?? "no notice")")
        #expect(!model.store.settings.general.builtInBlocklistsInstalled)
    }

    @Test("the built-in lists wait while the service holds settings the app cannot read")
    func builtInListsWaitWhileTheSettingsCannotBeSaved() async throws {
        let backend = FakeBackend()
        await backend.holdSettings(Data(#"{"schema":2}"#.utf8))
        let model = AppGraph.testing(notifier: RecordingNotifier())
        await model.store.attach(backend)
        model.lifecycle.installBuiltInBlocklistsOnce(from: shipped)
        #expect(model.store.blocklists.isEmpty)
        model.store.detach()
    }

    @Test("the live graph takes its pane from the switches and builds the controller only on request")
    func liveGraphTakesItsPaneFromTheEnvironmentAndBuildsTheControllerOnlyOnRequest() async throws {
        let folder = try scratch.directory()
        var built = 0
        let activator = RecordingActivator()
        let model = AppGraph.live(
            clock: ManualClock(), fileSystem: InMemoryFileSystem(),
            activatorFactory: { _ in
                built += 1
                return activator
            },
            switches: DevelopmentSwitches(["OPENCONNECTION_STATE_DIR": folder.path, "OPENCONNECTION_SETTINGS_PANE": SettingsPane.dns.rawValue]))
        #expect(model.navigator.settingsPane == .dns)
        #expect(!model.lifecycle.backgroundTasksRunning, "building the graph starts nothing")
        #expect(built == 0)
        #expect(model.activation.hasDeferredController)
        await model.activation.activate(.filterExtension)
        #expect(built == 1)
        #expect(activator.activated == [.filterExtension])
    }
}
