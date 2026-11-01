import Foundation
import Testing

@testable import OpenConnectionCLI

/// Preference values: dotted paths, flattening and command-line text.
struct JSONValueTests {
    @Test("JSON value paths and flattening")
    func jSONValuePathsAndFlattening() {
        var v = JSONValue.object([:])
        v.set("settings.security.allowTerminalAccess", to: .bool(true))
        v.set("flat.key", to: .string("x"))
        v.set("n", to: .number(3))
        #expect(v.lookup("settings.security.allowTerminalAccess") == .bool(true))
        #expect(v.flattened().map(\.0) == ["flat.key", "n", "settings.security.allowTerminalAccess"])
        v.set("settings.security.allowTerminalAccess", to: nil)
        #expect(v.lookup("settings.security.allowTerminalAccess") == nil)
        #expect(JSONValue.fromCommandLine("true", forceString: false) == .bool(true))
        #expect(JSONValue.fromCommandLine("true", forceString: true) == .string("true"))
        #expect(JSONValue.fromCommandLine("hello world", forceString: false) == .string("hello world"))
        #expect(JSONValue.fromCommandLine("[1,2]", forceString: false) == .array([.number(1), .number(2)]))
        #expect(JSONValue.string("a").compact == "a")
        #expect(JSONValue.bool(false).compact == "false")
    }
}
