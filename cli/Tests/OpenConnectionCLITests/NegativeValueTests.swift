import Foundation
import Testing

@testable import OpenConnectionCLI

struct NegativeValueTests {
    @Test("a value below zero is a value, not an option", arguments: ["-122.4", "-33", "-0.5", "-1e3"])
    func aNegativeNumberIsWritten(_ text: String) async throws {
        let service = FakeService()
        let run = await invoke(["write-preference", "settings.monitor.myLocation", #"{"latitude":1,"longitude":1,"name":"x"}"#], service: service)
        #expect(run.status == 0, "\(run.err)")
        let written = await invoke(["write-preference", "settings.monitor.myLocation.longitude", text], service: service)
        #expect(written.status == 0, "\(written.err)")
        #expect(try JSONValue.parse(service.settingsData).lookup("settings.monitor.myLocation.longitude") == .number(try #require(Double(text))))
    }

    @Test("a letter after a dash is still an unknown option")
    func anUnknownOptionIsStillRefused() async {
        let run = await invoke(["write-preference", "settings.x", "-nan"], service: FakeService())
        #expect(run.status == 2)
    }
}
