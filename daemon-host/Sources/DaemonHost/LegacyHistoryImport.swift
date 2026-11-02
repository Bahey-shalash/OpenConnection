import CryptoKit
import FileSystemPort
import Foundation
import PolicyService
import PolicyWire
import TrafficStats

/// The one-time import of the retired connection history's archive (`history.enc`, invariants.md D41) into the statistics store,
/// run once the hub has opened its store (history-store-design.md, section 4). The archive is read with the history key, imported
/// by rules 1 to 3, made durable by a compaction, and only then deleted (owner answer 6).
///
/// It is idempotent and crash-safe: until the delete, a crash or a failure leaves the archive in place, and the next start imports
/// it again, which changes nothing that was already imported. An archive that cannot be read (wrong key, damaged, too new) is left
/// untouched and logged, and the host runs on; so does a store that is unavailable.
struct LegacyHistoryImport {
    /// What one run did.
    enum Outcome: Equatable, Sendable {
        /// There is no archive (the import already ran, or the host never had one).
        case nothingToImport
        /// Imported, durable and deleted.
        case imported(LegacyImportReport)
        /// Imported and durable, but the archive could not be deleted: the next start imports it again, which changes nothing.
        case importedNotDeleted(LegacyImportReport)
        /// The archive cannot be read; it stays where it is. The text names the category only.
        case unreadable(String)
        /// The statistics store is rolled back or could not be opened; the archive waits for a usable one.
        case storeUnavailable
        /// The import or its compaction failed; the archive stays and the next start tries again.
        case failed
    }

    let url: URL
    let key: SymmetricKey
    let fileSystem: any FileSystem

    func run(into traffic: TrafficStatsHub) async -> Outcome {
        guard fileSystem.exists(url) else { return .nothingToImport }
        let archive: LegacyConnectionHistoryArchive
        do {
            guard try fileSystem.attributes(url).size <= LegacyConnectionHistoryArchive.maximumBytes else { throw TrafficStatsError.corrupt("size") }
            archive = try LegacyConnectionHistoryArchive(archive: try fileSystem.read(url), key: key)
        } catch {
            let reason = Self.category(error)
            Log.error(.statistics, "The old connection history (\(url.lastPathComponent)) cannot be read (\(reason)); it is left in place and not imported")
            return .unreadable(reason)
        }
        guard await traffic.integrity == .ok else {
            Log.error(.statistics, "The old connection history waits for a usable statistics store; it is left in place")
            return .storeUnavailable
        }
        let report: LegacyImportReport
        do { report = try await traffic.importLegacyHistory(archive) } catch {
            Log.error(.statistics, "Importing the old connection history failed; it is left in place and tried again at the next start")
            return .failed
        }
        Log.notice(
            .statistics,
            "Imported the old connection history: \(report.completed) completed, \(report.added) added, \(report.refused) refused, \(report.hidden) hidden")
        do { try fileSystem.remove(url) } catch {
            Log.error(.statistics, "The imported connection history could not be deleted; the next start imports it again")
            return .importedNotDeleted(report)
        }
        return .imported(report)
    }

    private static func category(_ error: any Error) -> String {
        switch error as? TrafficStatsError {
        case .wrongKeyOrCorrupt: "wrong key or damaged"
        case .unsupportedVersion: "a newer version"
        case .corrupt: "damaged"
        default: "unreadable file"
        }
    }
}
