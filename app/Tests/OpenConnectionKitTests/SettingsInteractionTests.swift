import AppKit
import Carbon.HIToolbox
import Foundation
import PolicyCore
import PortsTestSupport
import SwiftUI
import Testing
@testable import OpenConnectionKit

/// Loading a file over rules and settings, recording a shortcut and typing on the settings and System pages.
@MainActor @Suite(.publicSuffixList)
struct SettingsInteractionTests {
    private final class Vault: BackupVaulting, @unchecked Sendable {
        var failing = false
        private(set) var made = 0
        struct Refused: Error {}
        func saveCopy(lsbackup: Data, appState: Data, now: Date) throws -> URL {
            if failing { throw Refused() }
            made += 1
            return URL(fileURLWithPath: "/vault/copy.lsbackup")
        }
        func copies() -> [URL] { [] }
    }

    private func file() throws -> Data {
        let origin = makeStore()
        try origin.add(domainRule(.deny, "incoming.example.com", id: "incoming"))
        return try origin.exportBackup()
    }

    @Test("loading rules keeps a copy, says what was replaced and can go back")
    func loadingRulesCanBeTakenBack() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        try store.add(domainRule(.allow, "older.example.com", id: "older"))
        let vault = Vault()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        try backup.loadRules(try file(), name: "x.json")
        #expect(vault.made == 1)
        #expect(backup.loaded == LoadedRules(fileName: "x.json", rulesBefore: 2, rulesAfter: 1, changedProtection: false))
        try backup.goBack()
        #expect(store.rules.map(\.id).sorted() == ["old", "older"])
        #expect(backup.loaded == nil)
    }

    /// Rules, a group, profiles, the active one and settings, in a store of their own.
    private func filled(_ tag: String, active: Bool) throws -> RuleStore {
        let store = makeStore()
        try store.add(domainRule(.allow, "\(tag).example.com", id: "\(tag)-rule"))
        _ = try store.importBlocklist(Data("ads.\(tag).example.com\n".utf8), name: "\(tag) ads")
        _ = try store.addGroup(name: "\(tag) group")
        try store.addProfile(Profile(id: "\(tag)-home", name: "\(tag) home"))
        try store.addProfile(Profile(id: "\(tag)-work", name: "\(tag) work"))
        store.activeProfileID = active ? "\(tag)-work" : "\(tag)-home"
        return store
    }

    @Test("going back after loading a file finds rules, groups, profiles, the active profile and settings as they were")
    func goingBackRestoresEverything() throws {
        let store = try filled("old", active: true)
        store.settings.general.showMenuBarExtra = false
        let origin = try filled("new", active: false)
        origin.settings.general.filterEnabled.toggle()
        let before = try store.exportBackup()
        let settings = store.settings
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: Vault())
        try backup.loadRules(try origin.exportBackup(), name: "x.json")
        #expect(store.activeProfileID == "new-home")
        #expect(backup.loaded?.changedProtection == true)
        try backup.goBack()
        #expect(store.activeProfileID == "old-work")
        #expect(store.settings == settings)
        #expect(try store.exportBackup() == before)
    }

    @Test("a loaded file that turns rule editing off keeps its lock, and going back works once editing is on again")
    func goingBackKeepsALockTheFileBrought() throws {
        let store = try filled("old", active: true)
        let origin = try filled("new", active: false)
        origin.settings.security.allowRuleEditing = false
        let before = try store.exportBackup()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: Vault())
        try backup.loadRules(try origin.exportBackup(), name: "x.json")
        #expect(throws: (any Error).self) { try backup.goBack() }
        #expect(backup.loaded != nil)
        store.settings.security.allowRuleEditing = true
        try backup.goBack()
        try backup.confirmGoBack()
        #expect(try store.exportBackup() == before)
    }

    @Test("going back keeps a copy first and does not ask when only rule use changed since the load")
    func goingBackWithoutLaterChangesDoesNotAsk() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = Vault()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        try backup.loadRules(try file(), name: "x.json")
        store.repository.ruleMetadata["incoming"]?.useCount += 1
        try backup.goBack()
        #expect(vault.made == 2)
        #expect(backup.goBackCopyPath == nil)
        #expect(store.rules.map(\.id) == ["old"])
    }

    @Test("going back after later changes asks, says where the copy is, and replaces nothing until told to")
    func goingBackAfterLaterChangesAsks() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = Vault()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        try backup.loadRules(try file(), name: "x.json")
        try store.add(domainRule(.deny, "later.example.com", id: "later"))
        try backup.goBack()
        #expect(backup.goBackCopyPath == "/vault/copy.lsbackup")
        #expect(vault.made == 2)
        backup.keepChanges()
        #expect(store.rules.map(\.id).sorted() == ["incoming", "later"])
        #expect(backup.loaded != nil)
        try backup.goBack()
        try backup.confirmGoBack()
        #expect(store.rules.map(\.id) == ["old"])
        #expect(backup.loaded == nil)
    }

    @Test("nothing is replaced when the copy before going back cannot be made")
    func goingBackNeedsItsCopy() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = Vault()
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        try backup.loadRules(try file(), name: "x.json")
        vault.failing = true
        #expect(throws: (any Error).self) { try backup.goBack() }
        #expect(store.rules.map(\.id) == ["incoming"])
        #expect(backup.loaded != nil)
    }

    @Test("nothing is loaded when the copy cannot be made or editing is locked")
    func nothingIsLoadedWithoutACopyOrWhileLocked() throws {
        let store = makeStore()
        try store.add(domainRule(.allow, "old.example.com", id: "old"))
        let vault = Vault()
        vault.failing = true
        let backup = BackupController(store: store, authorizer: FixedAuthorizer(true), vault: vault)
        let data = try file()
        #expect(throws: (any Error).self) { try backup.loadRules(data, name: "x.json") }
        vault.failing = false
        store.settings.security.allowRuleEditing = false
        #expect(throws: (any Error).self) { try backup.loadRules(data, name: "x.json") }
        #expect(store.rules.map(\.id) == ["old"])
        #expect(backup.loaded == nil)
    }

    @Test("a dropped file goes where its kind belongs")
    func droppedFileIsRecognised() throws {
        #expect(DroppedFile(try file()) == .rulesAndSettings)
        #expect(DroppedFile(Data(#"{"mode":"enforce","lists":[]}"#.utf8)) == .policy)
        #expect(DroppedFile(Data("not a file of ours".utf8)) == .backup)
    }

    @Test("while recording a shortcut, Escape cancels, Delete clears and unusable keys are refused with the reason")
    func recordingAShortcutReadsTheKeys() throws {
        let keyboard = try HotKeyFakes.keyboard()
        func press(_ key: Int, _ modifiers: Int = 0, existing: [HotKeyAction: HotKeyCombo] = [:]) -> HotKeyPress {
            HotKeyPress(keyCode: UInt32(key), modifiers: UInt32(modifiers), action: .monitor, existing: existing, on: keyboard)
        }
        #expect(press(53) == .cancel)
        #expect(press(51) == .clear)
        #expect(press(117) == .clear)
        #expect(press(46) == .refuse(.needsModifier))
        #expect(press(46, shiftKey) == .refuse(.needsModifier))
        #expect(press(12, cmdKey) == .refuse(.reserved("⌘Q")))
        let taken = HotKeyCombo(keyCode: 46, modifiers: UInt32(controlKey | optionKey))
        #expect(press(46, controlKey | optionKey, existing: [.controlCenter: taken]) == .refuse(.duplicate(.controlCenter)))
        #expect(press(46, controlKey | optionKey) == .take(taken))
    }

    @Test("a dropped app means its program, and a dropped address goes into the address field")
    func droppedAppAndSiteFillTheFields() {
        let sim = Simulation(store: makeStore())
        sim.use(app: "/usr/bin/curl")
        #expect(sim.processPath == "/usr/bin/curl")
        sim.use(app: "/System/Applications/Calculator.app")
        #expect(sim.processPath == "/System/Applications/Calculator.app/Contents/MacOS/Calculator")
        sim.use(site: "192.0.2.7")
        #expect(sim.address == "192.0.2.7")
        #expect(sim.hostname.isEmpty)
        sim.use(site: "example.org")
        #expect(sim.hostname == "example.org")
        #expect(sim.canSimulate)
        sim.port = "70000"
        #expect(sim.portProblem != nil)
        #expect(!sim.canSimulate)
        sim.port = "443"
        sim.address = "12"
        #expect(sim.addressProblem != nil)
    }

    /// The digits up to the last one that still made a port were kept: "70000" became 7000 without a word.
    @Test("a number that is no port is refused, and not cut to one that is", arguments: [("70000", UInt16(0)), ("8443", 8443)])
    func typedPortIsKeptOrRefused(typed: String, kept: UInt16) throws {
        let graph = AppGraph.testing()
        graph.store.settings.dns.primary = DNSResolverChoice(dnsProtocol: .tls, host: "dns.example.org")
        graph.store.settings.dns.enabled = true
        let size = NSSize(width: 900, height: 1400)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentViewController = nil
            window.close()
        }
        window.contentViewController = NSHostingController(rootView: DNSPane().appParts(graph))
        window.setContentSize(size)
        window.layoutIfNeeded()
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        // The server, the address to reach it by, and then the port.
        let content = try #require(window.contentView)
        let port = try #require(fields(content).dropFirst(2).first)
        #expect(window.makeFirstResponder(port))
        let editor = try #require(port.currentEditor() as? NSTextView)
        for digit in typed { editor.insertText(String(digit), replacementRange: editor.selectedRange()) }
        window.makeFirstResponder(nil)
        #expect(graph.store.settings.dns.primary.port == kept)
        #expect(graph.store.settings.dns.primary.validate().isEmpty == (kept != 0))
    }

    @Test("a local range that cannot be added says why")
    func localRangeProblemIsSaid() {
        #expect(LocalRangeEntry.problem("", existing: []) == nil)
        #expect(LocalRangeEntry.problem("10.8.0.0/16", existing: []) == nil)
        #expect(LocalRangeEntry.problem("10.8.0.0/16", existing: ["10.8.0.0/16"]) != nil)
        #expect(LocalRangeEntry.problem("ten", existing: []) != nil)
    }
}
