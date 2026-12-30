import Foundation
@testable import OpenConnectionKit
import Testing

/// Views ask for the graph's parts by type, and a part missing from the environment stops the app when its view first shows. So every
/// part a view asks for has to be in `appParts`, the one place they are handed over, and no view may name the whole graph.
/// These read the view sources, which is why they are unit tests: nothing runs and nothing outside the repository is touched.
struct AppPartsTests {
    private var viewsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenConnectionKit/Views", isDirectory: true)
    }

    private func viewFiles() throws -> [(name: String, text: String)] {
        try FileManager.default.contentsOfDirectory(at: viewsFolder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }.map {
            ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8))
        }
    }

    private func matches(_ pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }

    @Test("every part a view asks for is handed over")
    func everyPartAViewAsksForIsHandedOver() throws {
        let files = try viewFiles()
        let scenes = try #require(files.first { $0.name == "Scenes.swift" }).text
        let handedOver = Set(try matches(#"\.?environment\(graph\.([\w.]+)\)"#, in: scenes))
        // The type each handed-over part has in `AppGraph`, as `appParts` lists it.
        let types = [
            "store.settingsStore": "SettingsStore", "store.repository": "RuleRepository", "store.mirror": "ConfigurationMirror", "alerts": "AlertCoordinator",
            "monitor": "MonitorScreenModel", "monitorActions": "MonitorActions", "rulesScreen": "RulesScreenModel",
            "home": "HomeModel", "appsScreen": "AppsScreenModel", "destinationsScreen": "DestinationsScreenModel",
            "profiles": "ProfileController", "network": "NetworkFollower", "activation": "ActivationModel", "simulation": "Simulation",
            "service": "ServiceConnection",
            "verdicts": "TemporaryVerdicts", "updates": "UpdateModel", "backup": "BackupController", "policyFile": "PolicyFileModel",
            "dns": "DNSDashboardModel",
            "destinations": "DestinationLog",
            "lists": "ListDownloader", "hotKeys": "HotKeyCoordinator", "navigator": "Navigator", "controls": "QuickControls", "menuBar": "MenuBarModel",
            "history": "ChangeHistory",
            "dnsTest": "DNSTestRunner", "dnsSettings": "DNSSettingsFollower",
            "programAccess": "ProgramAccessModel"
        ]
        #expect(handedOver == Set(types.keys))
        let available = Set(types.values)
        var asked = Set<String>()
        for file in files { asked.formUnion(try matches(#"@Environment\((\w+)\.self\)"#, in: file.text)) }
        #expect(!asked.isEmpty)
        #expect(asked.subtracting(available) == [], "views ask for a part that appParts does not hand over")
        #expect(available.subtracting(asked) == [], "appParts hands over a part no view reads")
    }

    /// A scene, a command or a piece of toolbar content is not given a view's environment: only views ask for parts.
    @Test("only views ask for parts")
    func onlyViewsAskForParts() throws {
        for file in try viewFiles() {
            for declaration in file.text.components(separatedBy: "\nstruct ") + file.text.components(separatedBy: "\npublic struct ")
            where declaration.hasPrefix("GlobalControls") || declaration.contains(": Commands {") || declaration.contains(": Scene {") {
                let end = declaration.components(separatedBy: "\n}\n").first ?? declaration
                #expect(try matches(#"@Environment\((\w+)\.self\)"#, in: end).isEmpty, "\(end)")
            }
        }
    }

    @Test("no view names the graph or the whole store")
    func noViewNamesTheGraphOrTheWholeStore() throws {
        for file in try viewFiles() where file.name != "Scenes.swift" {
            #expect(!file.text.contains("AppGraph"), "\(file.name)")
            #expect(!file.text.contains(": RuleStore"), "\(file.name)")
            #expect(!file.text.contains("AppModel"), "\(file.name)")
        }
    }
}
