import Foundation
import PolicyCore
import PolicyWire
import Testing

/// What programs other than the app may do (`ProgramAccess`), and the lines of the service's record of it.
struct ProgramAccessTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Pins invariants.md F32 and X26: which settings open what, for whom and for how long.
    @Test("a permission belongs to the origin whose switch is on, until its end")
    func whoHoldsAPermission() {
        var settings = ServiceSettings()
        #expect(settings.programAccess(of: .direct, at: now) == Set(ProgramAccess.allCases), "the app")
        #expect(settings.programAccess(of: .terminal, at: now).isEmpty)
        settings.allowTerminalAccess = true
        settings.programAccess = [.changeRules]
        #expect(settings.programAccess(of: .terminal, at: now).isEmpty, "without an end")
        settings.programAccessUntil = 1_800_000_001
        #expect(settings.programAccess(of: .terminal, at: now) == [.changeRules])
        #expect(settings.programAccess(of: .guiScripting, at: now).isEmpty)
        #expect(settings.programAccess(of: .terminal, at: now.addingTimeInterval(1)).isEmpty, "at its end")
    }

    @Test("a pause that a person set may end earlier, and lasting longer reduces protection")
    func theEndOfAPause() {
        func paused(until end: Date?) -> ServiceSettings {
            var settings = ServiceSettings()
            (settings.filterEnabled, settings.filterResumesAt) = (false, end)
            return settings
        }
        let current = paused(until: now)
        #expect(paused(until: nil).reducesProtection(of: current), "it would never end")
        #expect(paused(until: now.addingTimeInterval(1)).reducesProtection(of: current))
        #expect(!paused(until: now).reducesProtection(of: current))
        #expect(!paused(until: now.addingTimeInterval(-1)).reducesProtection(of: current))
        #expect(!ServiceSettings().reducesProtection(of: current), "on again")
        #expect(!paused(until: now).reducesProtection(of: paused(until: nil)), "off for good gets an end")
        // An end left from before says nothing while the filter is on.
        var on = ServiceSettings()
        on.filterResumesAt = now
        #expect(!ServiceSettings().reducesProtection(of: on))
    }

    @Test("a change names the kinds of its operations once each")
    func theNamesOfAChange() {
        let rule = Rule(id: "r", action: .deny)
        let change = ConfigurationChange(expectedRevision: 1, operations: [.upsertRule(rule), .deleteRule(id: "x"), .upsertRule(rule)])
        #expect(change.operationNames == ["deleteRule", "upsertRule"])
    }

    @Test("a line of the record keeps its form on the wire and on disk")
    func theLineKeepsItsForm() throws {
        var settings = ServiceSettings()
        settings.allowTerminalAccess = true
        settings.programAccess = [.readHistory, .changeRules]
        settings.programAccessUntil = 1_800_003_600
        let permitted = ProgramAccessEntry(
            time: 1_800_000_000, userID: 501, origin: .direct, operation: .updateSettings, outcome: .done, permitted: .init(settings))
        let refused = ProgramAccessEntry(
            time: 1_800_000_060, userID: 501, origin: .terminal, operation: .updateConfiguration, changes: ["upsertRule"], outcome: .refused)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode([permitted, refused]), as: UTF8.self)
        #expect(
            text == #"[{"count":1,"lastTime":1800000000,"operation":"updateSettings","origin":"direct","outcome":"done","permitted":"#
                + #"{"access":["changeRules","readHistory"],"scripting":false,"terminal":true,"until":1800003600},"time":1800000000,"userID":501},"#
                + #"{"changes":["upsertRule"],"count":1,"lastTime":1800000060,"operation":"updateConfiguration","origin":"terminal","#
                + #""outcome":"refused","time":1800000060,"userID":501}]"#)
        #expect(try JSONDecoder().decode([ProgramAccessEntry].self, from: Data(text.utf8)) == [permitted, refused])
        var later = refused
        later.time += 5
        #expect(later.repeats(refused))
        later.outcome = .done
        #expect(!later.repeats(refused))
    }
}
