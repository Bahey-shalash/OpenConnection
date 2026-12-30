import CryptoKit
import FileSystemPort
import Foundation

/// The way out of a damaged store: nothing can read it any more, and without a new one no user's traffic is recorded again.
extension PersistentTrafficHistory {
    /// Puts an empty store in the place of the damaged files of `directory`, which opens like any other. No copy of them is kept: they hold
    /// the history that the person asked to have erased.
    ///
    /// Call it only when opening failed with damage (`TrafficStatsError.isDamage`) and a person asked for a new start. Each old file stays
    /// until its replacement is complete, so after a failure on the way (a full disk) it can be tried again. The empty store takes
    /// the generation after the recorded one: it does not look like a rollback, and an older copy of the old files still does.
    public static func startAfresh(
        directory: URL, key: SymmetricKey, configuration: HistoryConfiguration, durable: Bool = true, generationProtection: GenerationProtection,
        fileSystem: any FileSystem = LiveFileSystem()
    ) throws {
        let counter = generationProtection.counter(in: directory, key: key, durable: durable, fileSystem: fileSystem)
        let generation = try recordedGeneration(counter) + 1
        let snapshot = directory.appendingPathComponent("traffic.snapshot")
        let journal = directory.appendingPathComponent("traffic.log")
        // The snapshot first: recovery skips the records of the old journal behind it, their numbers are lower.
        try writeSnapshot(
            TrafficHistory(configuration: configuration), seq: generation, to: snapshot, key: key, durable: durable, fileSystem: fileSystem)
        try writeLog(header: journal, durable: durable, fileSystem: fileSystem)
        try counter?.store(generation)
    }

    /// What the counter holds. A damaged counter keeps a store from opening too, and it cannot say what it held, so it starts again.
    private static func recordedGeneration(_ counter: (any GenerationCounterStore)?) throws -> UInt64 {
        do { return try counter?.load() ?? 0 } catch let error as TrafficStatsError where error.isDamage { return 0 }
    }
}
