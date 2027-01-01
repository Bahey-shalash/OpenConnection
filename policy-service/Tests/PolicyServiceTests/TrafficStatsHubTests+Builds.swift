import CryptoKit
import FileSystemPort
import Foundation
import Testing
import TrafficStats

@testable import PolicyService

/// The record of program builds names programs, so hiding a program's connections empties it too.
extension TrafficStatsHubTests {
    private func seen(_ hub: TrafficStatsHub, _ id: String, _ program: String, user: UInt32 = 501, at: Date) {
        hub.builds.note(program: program, codeHash: Data([1]), at: Int64(at.timeIntervalSince1970))
        hub.builds.note(program: program, codeHash: Data([2]), at: Int64(at.timeIntervalSince1970) + 1)
        hub.decisionMade(decision(id, process: program, host: "a.example", address: "198.51.100.1", user: user, at: at))
    }
    /// The programs with an update in the file on disk.
    private func onDisk(_ rig: Rig, _ programs: String...) -> [String] {
        let log = ProgramBuildLog(
            directory: rig.directory.appendingPathComponent("traffic"), key: SymmetricKey(data: Data(repeating: 6, count: 32)), fileSystem: LiveFileSystem())
        return programs.filter { !log.updates(of: $0).isEmpty }
    }

    @Test("hiding the last connection of a program takes its builds out of memory and the file")
    func hidingAProgramForgetsItsBuilds() async throws {
        let rig = try await rig()
        for (id, program, user) in [("g", "/Gone", 501), ("t1", "/Two", 501), ("t2", "/Two", 501), ("s1", "/Shared", 501), ("s2", "/Shared", 502)] {
            seen(rig.hub, id, program, user: UInt32(user), at: rig.clock.now)
        }
        await rig.hub.saveBuilds()
        #expect(onDisk(rig, "/Gone", "/Two", "/Shared") == ["/Gone", "/Two", "/Shared"])
        #expect(try await rig.hub.hide(userID: 501, flowIDs: ["g", "t1", "s1"]) == 3)
        #expect(rig.hub.builds.updates(of: "/Gone").isEmpty)
        #expect(onDisk(rig, "/Gone", "/Two", "/Shared") == ["/Two", "/Shared"], "a program with another connection, also another person's, keeps its builds")
        #expect(try await rig.hub.hide(userID: 501, flowIDs: ["t2"]) == 1)
        #expect(onDisk(rig, "/Two", "/Shared") == ["/Shared"])
    }
}
