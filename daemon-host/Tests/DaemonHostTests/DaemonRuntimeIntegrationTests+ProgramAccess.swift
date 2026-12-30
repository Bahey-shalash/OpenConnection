import Foundation
import PolicyService
import PolicyWire
import Testing

@testable import DaemonHost

extension DaemonRuntimeIntegrationTests {
    @Test("the record of what programs may do outlives a restart")
    func theRecordOfProgramAccessOutlivesARestart() async throws {
        let first = try await host()
        let app = try connect(first)
        let json = #"{"settings":{"security":{"allowTerminalAccess":true,"programAccess":["readHistory"],"programAccessUntil":4000000000}}}"#
        let payload = try WireCoding.encoder.encode(SettingsChange(expectedRevision: 0, data: Data(json.utf8)))
        _ = try await agentCall(ConfigurationRevisions.self, app) { $0.updateSettings(payload: payload, withReply: $1) }
        app.invalidate()
        try await first.runtime.stop()
        let mode = try FileManager.default.attributesOfItem(atPath: first.settings.resolvedAccessLogPath)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let second = try await host(existing: first)
        let again = try connect(second)
        let log = try await agentCall([ProgramAccessEntry].self, again) { $0.programAccessLog?(withReply: $1) }
        #expect(log.map(\.permitted?.access) == [["readHistory"]])
        again.invalidate()
        try await second.runtime.stop()
    }

    @Test("the app can have the data go with the service, and nothing is deleted before it ends")
    func theAppCanHaveTheDataGoWithTheService() async throws {
        let host = try await host()
        let app = try connect(host)
        #expect(!host.runtime.removesDataNow)
        let notice = try await agentCall(RemovalNotice.self, app) { $0.setErasesOnRemoval?(true, withReply: $1) }
        #expect(notice.seconds == DataRemovalOrder.lasts)
        #expect(host.runtime.removesDataNow)
        #expect(FileManager.default.fileExists(atPath: host.settings.configurationPath))
        let takenBack = try await agentCall(RemovalNotice.self, app) { $0.setErasesOnRemoval?(false, withReply: $1) }
        #expect(takenBack.seconds == 0)
        #expect(!host.runtime.removesDataNow)
        app.invalidate()
        try await host.runtime.stop()
    }
}
