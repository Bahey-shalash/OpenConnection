import Foundation
import PolicyCore
import PolicyWire
import SharedTestSupport
import Testing

@testable import OpenConnectionKit

/// The command line checks a setting against a table of its own (`PreferenceKinds` in cli) before it writes it, because the app reads all
/// settings or none. Its tests keep that table in a file, and here the file is held against the type the app reads.
struct PreferenceKindsTests {
    private struct Table: Decodable {
        var kinds: [String: String]
        var required: [String]
    }
    private static func table() throws -> Table {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let file = repository.appendingPathComponent("cli/Tests/OpenConnectionCLITests/SettingsCommandsTests.swift")
        return try JSONDecoder().decode(Table.self, from: GoldenFile.read("PreferenceKinds", "kinds.json", filePath: file.path))
    }

    /// Settings in which nothing is nil and no list is empty, so that every key is written.
    private static func full() -> AppSettings {
        var settings = FixedAppState.settings()
        let server = DNSResolverChoice(preset: "Quad9", host: "dns.example.net", port: 853, bootstrapAddress: "192.0.2.1")
        (settings.dns.primary, settings.dns.secondary) = (server, server)
        settings.dns.profileResolvers = ["p": DNSProfileResolver(primary: server, secondary: server)]
        settings.dns.exceptions = [DNSException(domain: "a.example.com", profileID: "p")]
        settings.dns.disabledInProfiles = ["q"]
        settings.general.filterResumesAt = FixedAppState.used
        settings.general.filterDamagedStateDefault = .allow
        settings.hotKeys.controlCenter = settings.hotKeys.monitor
        settings.monitor.additionalLocalRanges = ["192.0.2.0/24"]
        settings.profiles.unknownNetworkProfileID = "p"
        settings.security.programAccess = [.readHistory]
        settings.security.programAccessUntil = 1
        return settings
    }
    /// Its entries are read one by one, and one that is wrong costs only itself.
    private static let readOneByOne = "settings.profiles.rememberedNetworks"
    private static func emptyParts(of value: Any, at path: String) -> [String] {
        if path == readOneByOne { return [] }
        let mirror = Mirror(reflecting: value)
        if [.optional, .collection, .dictionary].contains(mirror.displayStyle), mirror.children.isEmpty { return [path] }
        return mirror.children.flatMap { emptyParts(of: $0.value, at: "\(path).\($0.label ?? "*")") }
    }
    private static func object(_ settings: AppSettings) throws -> [String: Any] {
        let data = try SettingsEnvelope(settings: settings, groups: [:], rules: [:]).encoded()
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// `value` with what is at `path` replaced, or taken out for nil. `*` is the first entry.
    private static func replacing(_ path: ArraySlice<Substring>, in value: Any, with new: Any?) -> Any? {
        guard let name = path.first else { return new }
        if var list = value as? [Any] {
            let entry = replacing(path.dropFirst(), in: list[0], with: new)
            if let entry { list[0] = entry } else { list.removeFirst() }
            return list
        }
        guard var group = value as? [String: Any] else { return nil }
        let key = name == "*" ? group.keys.sorted()[0] : String(name)
        group[key] = group[key].map { replacing(path.dropFirst(), in: $0, with: new) } ?? new
        return group
    }
    private static func canRead(_ envelope: Any?) throws -> Bool {
        let data = try JSONSerialization.data(withJSONObject: #require(envelope))
        return (try? SettingsEnvelope.decode(data)) != nil
    }

    private static var samples: [String: [Any]] {
        [
            "trueOrFalse": [true, false], "number": [0, -1.5, 1e300], "wholeNumber": [0, -9_007_199_254_740_992, 9_007_199_254_740_992],
            "port": [0, 65_535], "keyCode": [0, 4_294_967_295], "text": ["", "anything"], "date": ["2026-01-31T18:00:00Z"], "list": [[Any]()],
            "group": [[String: Any]()]
        ]
    }

    @Test("a setting that is added gets a kind for the command line")
    func everySettingHasAKind() throws {
        #expect(Self.emptyParts(of: Self.full(), at: "settings") == [], "give it a value in `full`, so that it is written")
        let table = try Self.table()
        func look(_ value: Any, _ path: String) {
            #expect(table.kinds[path] != nil, "\(path) needs its kind in cli's PreferenceKinds")
            let entries: [(String, Any)]
            if let group = value as? [String: Any] { entries = group.map { ($0.key, $0.value) } } else { entries = (value as? [Any] ?? []).map { ("*", $0) } }
            for (name, entry) in entries {
                let isOwn = table.kinds[path + ".*"] != nil
                if path == Self.readOneByOne { continue }
                look(entry, "\(path).\(isOwn ? "*" : name)")
            }
        }
        look(try #require(Self.object(Self.full())["settings"]), "settings")
    }

    @Test("the app can read whatever the command line lets through")
    func whatIsLetThroughCanBeRead() throws {
        let table = try Self.table()
        let whole = try Self.object(Self.full())
        #expect(try Self.canRead(whole))
        for (path, kind) in table.kinds {
            let parts = path.split(separator: ".")[...]
            let needs = table.required.contains { $0.hasPrefix(path + ".") && !$0.dropFirst(path.count + 1).contains(".") }
            for sample in try #require(Self.samples[kind], "\(kind)") where !needs {
                #expect(try Self.canRead(Self.replacing(parts, in: whole, with: sample)), "\(path) = \(sample)")
            }
            // Entries that no kind covers have to be read whatever they are.
            if kind == "list", table.kinds[path + ".*"] == nil { #expect(try Self.canRead(Self.replacing(parts, in: whole, with: [1])), "\(path)") }
            let isNeeded = table.required.contains(path)
            if !isNeeded, parts.last != "*" { #expect(try Self.canRead(Self.replacing(parts, in: whole, with: NSNull())), "\(path) = null") }
            #expect(try Self.canRead(Self.replacing(parts, in: whole, with: nil)) == !isNeeded, "\(path) taken out")
        }
    }
}
