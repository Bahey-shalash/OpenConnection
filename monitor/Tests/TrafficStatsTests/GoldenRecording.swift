import Foundation
import SharedTestSupport

@testable import TrafficStats

/// Records every committed golden of this package once per process, before any test reads one.
///
/// `OPENCONNECTION_RECORD_GOLDEN=1` makes the suites that read goldens call `recordOnce()` in their `init`. The first call writes
/// the store files (sealed with random nonces, so each recording differs), the snapshot payloads and the query answers; every other
/// call, from any suite running in parallel, waits for that to finish. Without the variable it returns at once.
actor GoldenRecording {
    static let shared = GoldenRecording()

    private var recording: Task<Void, any Error>?

    func recordOnce(filePath: String = #filePath) async throws {
        guard GoldenFile.isRecording else { return }
        if recording == nil { recording = Task { try await Self.record(filePath: filePath) } }
        try await recording?.value
    }

    private static func record(filePath: String) async throws {
        let folder = ScratchFolder("golden")
        for (topic, build) in [
            (TrafficStoreFixture.topic, TrafficStoreFixture.build(in:)), (TrafficStoreV4Fixture.topic, TrafficStoreV4Fixture.build(in:))
        ] {
            let directory = try folder.storeDirectory()
            try await build(directory)
            for name in TrafficStoreFixture.files {
                try GoldenFile.record(Data(contentsOf: directory.appendingPathComponent(name)), topic, name, filePath: filePath)
            }
        }
        try GoldenFile.record(
            Data(try TrafficStoreFixture.fixedHistory().encodeSnapshot()), TrafficStoreFixture.topic, "snapshot-payload.bin", filePath: filePath)
        try GoldenFile.record(
            Data(try TrafficStoreV4Fixture.fixedHistory().encodeSnapshot()), TrafficStoreV4Fixture.topic, "snapshot-payload.bin", filePath: filePath)
        try GoldenFile.record(
            Data(try TrafficQueryRangeFixture.answers(configuration: HistoryConfiguration()).utf8), TrafficQueryRangeFixture.topic,
            TrafficQueryRangeFixture.fileName, filePath: filePath)
    }
}
