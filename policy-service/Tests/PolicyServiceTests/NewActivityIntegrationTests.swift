import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing
import TrafficStats

@testable import PolicyService

/// New activity from an admitted connection to the reply, and what is kept on disk for it.
@Suite(.tags(.integration))
struct NewActivityIntegrationTests {
    let scratch = ScratchFolder("new-activity")

    private func file(_ rig: FeedRig) -> URL { rig.directory.appendingPathComponent("traffic/programs.builds") }

    @Test("a program's first connection is new, its build is kept, and an update without a new server is told")
    func fromAdmissionToReply() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        let hub = try #require(rig.hub)
        try await rig.admit(UUID())
        await hub.saveBuilds()
        #expect(FileManager.default.fileExists(atPath: file(rig).path))
        let first = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery())
        let row = try #require(first.programs.first)
        #expect(first.programs.count == 1)
        #expect(row.kind == .newProgram)
        #expect(row.newServers.map(\.name) == ["203.0.113.10"])
        #expect(row.updates.isEmpty)
        #expect(try await hub.newActivity(viewer: rig.user + 1, TrafficNewActivityQuery()).programs.isEmpty)

        rig.clock.advance(by: 10 * 86_400)
        let at = Int64(rig.clock.now().timeIntervalSince1970)
        _ = hub.builds.note(program: row.process, codeHash: Data([1]), at: at)
        try await rig.admit(UUID())
        let later = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery())
        #expect(later.programs.map(\.kind) == [.updated])
        #expect(later.programs.first?.updates == [at])
        let since = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery(process: row.process, sinceUpdate: true))
        #expect(since.since == at)
        await #expect(throws: ServiceError.self) { try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery(process: "/none", sinceUpdate: true)) }
        await #expect(throws: ServiceError.self) { try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery(sinceUpdate: true)) }
        await #expect(throws: ServiceError.self) { try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery(windowSeconds: 0)) }

        _ = try await hub.eraseHistory(EraseHistoryRequest())
        #expect(!FileManager.default.fileExists(atPath: file(rig).path))
        #expect(hub.builds.updates(of: row.process).isEmpty)
    }

    @Test("the time asked about ends now, also without any or any recent connection")
    func theTimeAskedAboutEndsNow() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        let hub = try #require(rig.hub)
        func now() -> Int64 { Int64(rig.clock.now().timeIntervalSince1970) }
        let empty = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery())
        #expect(empty.until == now())
        #expect(empty.since == now() - 86_400)
        try await rig.admit(UUID())
        rig.clock.advance(by: 3 * 86_400)
        #expect(try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery()).programs.isEmpty, "three days ago is not in the last day")
    }

    @Test("the address that stands for no address is not a new server")
    func noAddressIsNoServer() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        let hub = try #require(rig.hub)
        try await rig.admit(UUID(), address: "::")
        try await rig.admit(UUID(), address: "0.0.0.0")
        #expect(try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery()).programs.isEmpty)
        try await rig.admit(UUID())
        let found = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery())
        #expect(found.programs.flatMap { $0.newServers.map(\.name) } == ["203.0.113.10"])
    }

    @Test("the host's tick saves a new build a minute after it was seen")
    func theTickSavesANewBuild() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        let hub = try #require(rig.hub)
        try await rig.admit(UUID())
        await hub.saveBuilds(at: rig.clock.now().addingTimeInterval(TrafficStatsHub.buildSaveDelay - 1))
        #expect(!FileManager.default.fileExists(atPath: file(rig).path))
        await hub.saveBuilds(at: rig.clock.now().addingTimeInterval(TrafficStatsHub.buildSaveDelay))
        #expect(FileManager.default.fileExists(atPath: file(rig).path))
    }

    @Test("without recording nothing names a program on disk")
    func withoutRecording() async throws {
        let rig = try FeedRig.make(scratch: scratch)
        let hub = try #require(rig.hub)
        hub.setRecording(false)
        try await rig.admit(UUID())
        await hub.saveBuilds()
        let reply = try await hub.newActivity(viewer: rig.user, TrafficNewActivityQuery())
        #expect(!reply.recording)
        #expect(reply.programs.isEmpty)
        let program = try #require(Bundle.main.executablePath)
        #expect(hub.builds.note(program: program, codeHash: Data([1]), at: 1) == false, "switched off")
    }

    @Test("a reader asks for its own programs over the agent interface")
    func overTheAgentInterface() async throws {
        let harness = try await ServiceHarness.make(rules: [], writers: [])
        let agent = harness.connectAgent()
        let payload = try WireCoding.encoder.encode(TrafficNewActivityQuery())
        let reply = try await harness.agentDecode(TrafficNewActivity.self, agent) { $0.trafficNewActivity?(payload: payload, withReply: $1) }
        #expect(reply.programs.isEmpty)
        #expect(reply.recording)
    }
}
