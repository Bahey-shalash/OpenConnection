import AppKit
import PolicyWire
import SharedTestSupport
import SwiftUI
import Testing

@testable import OpenConnectionKit

/// What VoiceOver finds on each page and sheet: every control has a name, and nothing is an element of no kind, which it ends with "empty".
///
/// It reads the accessibility tree that AppKit builds for a window that never comes on screen, so it needs a window-server session: an
/// integration suite.
@Suite(.tags(.integration), .serialized) @MainActor struct SpokenNamesIntegrationTests {
    private func graph() -> AppGraph {
        let graph = AppGraph.testing(notifier: RecordingNotifier())
        graph.store.settings.general.welcomeShown = true
        return graph
    }

    @Test(
        "every control of the main window has a name",
        arguments: [
            MainDestination.home, .activity, .apps("/usr/bin/curl"), .destinations, .alerts, .rules(.all), .blocklists, .subscriptions(), .dns, .profiles,
            .status(.components), .status(.service), .status(.simulation)
        ])
    func mainWindowControlsHaveNames(page: MainDestination) {
        #expect(SpokenTree.faults(in: MainWindowView(start: page).appParts(graph())) == [])
    }

    @Test("every control of Settings has a name")
    func settingsControlsHaveNames() {
        let graph = graph()
        for tab in SettingsPane.tabs {
            graph.navigator.settingsPane = tab.pane
            #expect(SpokenTree.faults(in: SettingsView().appParts(graph)) == [], "\(tab.pane)")
        }
    }

    @Test("the fields of a DNS server of one's own have names")
    func customServerFieldsHaveNames() {
        let graph = graph()
        graph.store.settings.dns.primary.preset = nil
        graph.navigator.settingsPane = .dns
        #expect(SpokenTree.faults(in: SettingsView().appParts(graph)) == [])
    }

    @Test("every control of the sheets has a name")
    func sheetControlsHaveNames() {
        let graph = graph()
        let sheets: [(String, AnyView)] = [
            ("group", AnyView(NewGroupSheet { _ in })), ("list", AnyView(NewBlocklistSheet { _ in })), ("profile", AnyView(NewProfileSheet { _ in })),
            ("rule", AnyView(RuleEditorView(now: graph.store.now, rule: nil, style: .sheet) { _ in })), ("site", AnyView(AllowedSiteSheet())),
            ("exception", AnyView(DNSExceptionSheet())), ("apps", AnyView(InstalledAppsSheet())), ("backup", AnyView(BackupWizardView())),
            ("place", AnyView(PlaceSearchSheet { _ in })), ("tour", AnyView(WelcomeTourView())),
            ("online list", AnyView(NewBlocklistSheet(url: "https://lists.example.org/ads.txt") { _ in })), ("policy", AnyView(PolicyFileSheet())),
            ("export", AnyView(PolicyFileExportSheet())),
            ("import", AnyView(RuleImportSheet(name: "Shop", rules: [], group: nil) { _ in }))
        ]
        for (name, sheet) in sheets { #expect(SpokenTree.faults(in: sheet.appParts(graph)) == [], "\(name)") }
    }

    @Test("every control of the menu bar panel and the DNS log has a name")
    func panelAndLogControlsHaveNames() {
        #expect(SpokenTree.faults(in: MenuBarContent().appParts(graph())) == [])
        #expect(SpokenTree.faults(in: DNSLogView().appParts(graph())) == [])
    }

    @Test("the dimmed line of the menu, with the service away, names the way the switch would go")
    func theDimmedSwitchNamesItsDirection() async {
        let graph = AppGraph.testing()
        await graph.store.attach(FakeBackend())
        graph.store.settings.general.filterEnabled = false
        graph.store.mirror.suspendRemote()
        let menu = VStack { ProtectionMenuItems() }.appParts(graph)
        #expect(SpokenTree.lockedButtons(in: menu).contains(tr("Turn On Protection")))
    }

    @Test("every control of the question window has a name, and the question is there in one sentence")
    func questionControlsHaveNames() {
        let graph = graph()
        #expect(SpokenTree.faults(in: AlertWindowView().appParts(graph)) == [])
        let request = sampleRequest()
        graph.alerts.enqueue(request)
        graph.alerts.enqueue(sampleRequest(host: "b.example.org"))
        graph.alerts.queue.detailsOpen = true
        #expect(SpokenTree.faults(in: AlertWindowView().appParts(graph)) == [])
        #expect(SpokenTree.names(in: AlertWindowView().appParts(graph)).contains(graph.alerts.sentence(for: request)))
        graph.alerts.queue.minimize()
        #expect(SpokenTree.faults(in: AlertWindowView().appParts(graph)) == [])
    }

    @Test("a fact is read with what it is, although it can be selected")
    func factsAreReadWithTheirNames() {
        #expect(SpokenTree.names(in: RuleFactsGrid(facts: [("Used", "never")])).contains("Used, never"))
    }

    @Test("an explanation opens where nothing can be changed")
    func explanationsWorkInLockedSettings() {
        let pane = VStack {
            HelpButton(topic: .encryptedLookups)
            Button("Change") {}
        }
        #expect(SpokenTree.lockedButtons(in: pane.disabled(true)) == ["Change"])
    }

    @Test("with rule editing off, the Map still leads to the rules of a row")
    func theMapLeadsToTheRulesWhileEditingIsOff() {
        let graph = graph()
        graph.store.settings.security.allowRuleEditing = false
        let row = MonitorRow(id: "r", level: .domain, title: "example.com")
        let inspector = MonitorInspector(row: row, collapsed: .constant([]), showSummary: {}, open: { _ in }).appParts(graph)
        #expect(SpokenTree.names(in: inspector).contains(tr("Show Rules")))
        #expect(!SpokenTree.lockedButtons(in: inspector).contains(tr("Show Rules")))
    }

    /// "End" could be pressed there and did nothing but show an error, while the same button on Home was greyed out.
    @Test("an answer for now cannot be ended from the menu bar panel while rule editing is off")
    func thePanelRespectsTheLockOfTheRules() {
        let graph = graph()
        #expect(graph.verdicts.denyTemporarily(processPath: "/usr/bin/curl"))
        let end = tr("End") + ", curl"
        #expect(SpokenTree.names(in: MenuBarContent().appParts(graph)).contains(end))
        #expect(!SpokenTree.lockedButtons(in: MenuBarContent().appParts(graph)).contains(end))
        graph.store.settings.security.allowRuleEditing = false
        #expect(SpokenTree.lockedButtons(in: MenuBarContent().appParts(graph)).contains(end))
    }

    @Test("a page cannot change a setting while the settings are locked or the service is away", arguments: [true, false])
    func pagesRespectTheLockOfTheSettings(isLocked: Bool) async {
        let graph = AppGraph.testing()
        await graph.store.attach(FakeBackend())
        graph.store.settings.monitor.recordHistory = false
        graph.store.settings.profiles.automaticSwitching = false
        func locked() -> [String] {
            SpokenTree.lockedButtons(in: DestinationsView().appParts(graph)) + SpokenTree.lockedButtons(in: NewProfileSheet { _ in }.appParts(graph))
        }
        #expect(!locked().contains(tr("Turn On Recording")) && !locked().contains(tr("Turn On")))
        if isLocked { graph.store.settings.security.allowSettingsEditing = false } else { graph.store.mirror.suspendRemote() }
        #expect(locked().contains(tr("Turn On Recording")) && locked().contains(tr("Turn On")))
    }

    @Test("neither menu bar nor DNS page switches blocking in DNS while the settings are locked or the service is away", arguments: [true, false])
    func blockingInDNSRespectsTheLockOfTheSettings(isLocked: Bool) async throws {
        let graph = AppGraph.testing()
        await graph.store.attach(FakeBackend())
        graph.dns.source = try FakeDNS()
        await graph.dns.refreshMetrics()
        func locked() -> [String] { SpokenTree.lockedButtons(in: BlockInDNSItem().appParts(graph), roles: ["AXCheckBox"]) }
        func lockedOnThePage() -> [String] { SpokenTree.lockedButtons(in: DNSDashboardView().appParts(graph), roles: ["AXCheckBox"]) }
        #expect(locked() == [] && lockedOnThePage() == [])
        #expect(SpokenTree.names(in: DNSDashboardView().appParts(graph)).contains(tr(SettingsText.blockInDNS)))
        if isLocked { graph.store.settings.security.allowSettingsEditing = false } else { graph.store.mirror.suspendRemote() }
        #expect(locked() == [tr(SettingsText.blockInDNS)])
        #expect(lockedOnThePage().count == 1, "it is the only switch there")
    }

    /// A Mac on which macOS lists every part as on.
    private final class AllOn: SystemExtensionActivating {
        func state(of component: ActivationComponent) -> ActivationState { .active }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .active }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
        func refreshState() async {}
    }
    @Test("the welcome says that everything is running only when the parts answer")
    func theWelcomeLooksWhetherThePartsAnswer() async throws {
        let graph = AppGraph.testing(activator: AllOn())
        graph.store.settings.general.welcomeShown = true
        await graph.activation.refreshFromSystem()
        try #require(graph.controls.protection == .noService)
        // Just turned on, and with protection off: no part has answered yet, although none is called silent.
        graph.controls.beginStart()
        try #require(graph.controls.protection == .starting)
        #expect(!SpokenTree.names(in: WelcomeTourView(page: 2).appParts(graph)).contains("Everything is running."))
        graph.controls.serviceLeft()
        graph.controls.filterEnabled = false
        #expect(!SpokenTree.names(in: WelcomeTourView(page: 2).appParts(graph)).contains("Everything is running."))
        graph.controls.filterEnabled = true
        let silent = SpokenTree.names(in: WelcomeTourView(page: 2).appParts(graph))
        #expect(!silent.contains("Everything is running.") && silent.contains { $0.contains(ActivationState.notAnswering.title) })
        let backend = FakeBackend()
        await backend.setVerification(
            FilterVerificationStatus(enabled: false, reportsChecked: 0, mismatchCount: 0, recent: [], filterConnected: true, dnsProxyConnected: true))
        await graph.store.attach(backend)
        #expect(SpokenTree.names(in: WelcomeTourView(page: 2).appParts(graph)).contains("Everything is running."))
    }

    /// macOS lists the filter as failed while the service still waits to be allowed.
    private final class OneFailed: SystemExtensionActivating {
        func state(of component: ActivationComponent) -> ActivationState {
            component == .filterExtension ? .failed("not allowed") : .awaitingUserApproval
        }
        func activate(_ component: ActivationComponent) async -> ActivationState { .active }
        func deactivate(_ component: ActivationComponent) async -> ActivationState { .active }
        func activeProfileDidChange(_ id: String?) {}
        func uninstallAll(beforeServiceLeaves: (@MainActor () async -> String?)?) async -> String { "" }
        func refreshState() async {}
    }
    @Test("a part that failed can be asked for again in the welcome while another one waits")
    func theWelcomeAsksAgainForAFailedPart() async {
        let graph = AppGraph.testing(activator: OneFailed())
        await graph.activation.refreshFromSystem()
        let names = SpokenTree.names(in: WelcomeTourView(page: 2).appParts(graph))
        #expect(names.filter { $0.hasPrefix("Try Again") }.count == 1, "\(names)")
    }

    @Test("a change of the key or the log that the service refuses is told where it was asked for")
    func aRefusedChangeOfTheKeyOrTheLogIsTold() async throws {
        let graph = graph()
        await graph.store.attach(FakeBackend())
        func names() -> [String] { SpokenTree.names(in: EncryptionAndLoggingSection().appParts(graph)) }
        await graph.store.mirror.setLogCategory("no such category", level: .debug)
        let problem = try #require(graph.store.mirror.syncMessage)
        #expect(names().contains { $0.contains(problem) }, "\(names())")
        await graph.store.mirror.setLogCategory("*", level: .debug)
        #expect(!names().contains { $0.contains(problem) })
    }

    @Test("a control without a name and an element of no kind are found")
    func faultsAreFound() {
        let view = VStack {
            TextField(text: .constant(""), prompt: nil) { EmptyView() }
            HStack { Text(verbatim: "3") }.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: "three"))
        }
        #expect(SpokenTree.faults(in: view) == ["AXTextField without a name", "“three” is of no kind"])
    }
}

/// Reads the accessibility tree by selector: SwiftUI's elements answer the accessibility messages without adopting the protocol, and some of
/// them with attributed strings.
@MainActor private enum SpokenTree {
    private static let named: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXTextField", "AXSlider", "AXLink", "AXRadioGroup", "AXOutline", "AXTable"
    ]
    /// Drawn and named by macOS: the buttons of the window, the arrows of scroll bars and steppers, the search field of a toolbar.
    private static let ofTheSystem: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage",
        "AXDecrementPage", "AXSearchField"
    ]

    static func faults(in view: some View) -> [String] { read(view) { faults(of: $0, depth: 0) } }
    /// What the elements are called, from top to bottom.
    static func names(in view: some View) -> [String] { read(view) { names(of: $0, depth: 0) } }
    /// The buttons that cannot be pressed.
    static func lockedButtons(in view: some View, roles: [String] = ["AXButton", "AXLink"]) -> [String] {
        read(view) { lockedButtons(of: $0, roles, depth: 0) }
    }
    private static func read(_ view: some View, _ look: (NSWindow) -> [String]) -> [String] {
        // SwiftUI builds the tree only for a reader.
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let size = NSSize(width: 1200, height: 1000)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentViewController = nil
            window.close()
        }
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(size)
        window.layoutIfNeeded()
        // The first reading makes the elements, the second one finds them filled.
        _ = look(window)
        window.layoutIfNeeded()
        return look(window)
    }

    private static func names(of element: NSObject, depth: Int) -> [String] {
        guard depth < 60 else { return [] }
        let children = (ask(element, "accessibilityChildren") as? [NSObject]) ?? []
        let name = text(element, "accessibilityLabel")
        // A line of text has its words as its value.
        return [name.isEmpty ? text(element, "accessibilityValue") : name] + children.flatMap { names(of: $0, depth: depth + 1) }
    }

    private static func lockedButtons(of element: NSObject, _ roles: [String], depth: Int) -> [String] {
        guard depth < 60 else { return [] }
        let children = (ask(element, "accessibilityChildren") as? [NSObject]) ?? []
        let isLocked =
            roles.contains(text(element, "accessibilityRole")) && ["", "AXSwitch"].contains(text(element, "accessibilitySubrole"))
            && element.responds(to: NSSelectorFromString("isAccessibilityEnabled")) && element.value(forKey: "accessibilityEnabled") as? Bool == false
        return (isLocked ? [text(element, "accessibilityLabel")] : []) + children.flatMap { lockedButtons(of: $0, roles, depth: depth + 1) }
    }

    private static func faults(of element: NSObject, depth: Int) -> [String] {
        guard depth < 60 else { return [] }
        let children = (ask(element, "accessibilityChildren") as? [NSObject]) ?? []
        return (fault(of: element).map { [$0] } ?? []) + children.flatMap { faults(of: $0, depth: depth + 1) }
    }
    private static func fault(of element: NSObject) -> String? {
        let role = text(element, "accessibilityRole")
        let name = text(element, "accessibilityLabel") + text(element, "accessibilityTitle")
        if role == "AXUnknown", !name.isEmpty { return "“\(name)” is of no kind" }
        guard named.contains(role), name.isEmpty, !ofTheSystem.contains(text(element, "accessibilitySubrole")),
            ask(element, "accessibilityTitleUIElement") == nil
        else { return nil }
        return role + " without a name"
    }
    private static func ask(_ element: NSObject, _ message: String) -> Any? {
        let selector = NSSelectorFromString(message)
        return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
    }
    private static func text(_ element: NSObject, _ message: String) -> String {
        let answer = ask(element, message)
        return (answer as? NSAttributedString)?.string ?? (answer as? String) ?? ""
    }
}
