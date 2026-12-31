import Foundation
import Testing

@testable import OpenConnectionCLI

struct PluralTests {
    @Test("a count of one reads as one")
    func aCountOfOne() async {
        #expect(Format.count(1, "rule") == "1 rule" && Format.count(0, "rule") == "0 rules")
        #expect(Format.count(UInt64(1), "entry", "entries") == "1 entry")
        let files = MemoryFiles()
        let service = FakeService(configuration: sampleConfiguration())
        let run = await invoke(["export-model", "/tmp/m"], service: service, files: files)
        #expect(run.err.contains("3 rules, 2 groups, 2 profiles"), "\(run.err)")
        let restored = await invoke(["restore-model", "--map-users", "501 > 501", "--dry-run", "/tmp/m"], service: service, files: files)
        #expect(restored.out.contains("2 rules, 2 groups, 2 profiles (1 rule of unmapped users dropped)"), "\(restored.out)")
    }
}
