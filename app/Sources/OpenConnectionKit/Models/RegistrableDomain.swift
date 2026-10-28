import Foundation
import TrafficStats

/// Registrable domain ("eTLD+1") of a hostname. Uses the monitor package's pinned Public Suffix List when the app can
/// find it, and the last two labels otherwise (which is wrong for names such as `bbc.co.uk`). Names that are themselves
/// a public suffix, single labels and IP literals have none.
public enum RegistrableDomain {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var list: PublicSuffixList?

    public static var usesPublicSuffixList: Bool {
        lock.lock()
        defer { lock.unlock() }
        return list != nil
    }
    public static func use(_ newList: PublicSuffixList?) {
        lock.lock()
        list = newList
        lock.unlock()
    }

    /// Loads the pinned list only when its resource is present. `Bundle.module` aborts the process when the resource
    /// bundle is missing, so existence is checked first. A packaged app carries the list in its main bundle.
    public static func loadBundledIfAvailable() {
        let main = Bundle.main
        let spmBundle = main.bundleURL.appendingPathComponent("OpenConnectionMonitor_TrafficStats.bundle")
        let inResources = main.url(forResource: "public_suffix_list", withExtension: "dat") != nil
        guard inResources || FileManager.default.fileExists(atPath: spmBundle.path) else { return }
        use(PublicSuffixList.bundled)
    }

    public static func of(_ host: String) -> String? {
        lock.lock()
        let current = list
        lock.unlock()
        if let current { return current.registrableDomain(of: host) }
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2, !host.contains(":"), labels.contains(where: { Int($0) == nil }) else { return nil }
        return labels.suffix(2).joined(separator: ".")
    }
}
