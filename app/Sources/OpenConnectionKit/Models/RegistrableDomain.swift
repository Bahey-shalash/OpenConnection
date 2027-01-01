import Foundation
import Synchronization
import TrafficStats

/// Registrable domain ("eTLD+1") of a hostname. Uses the monitor package's pinned Public Suffix List when the app can
/// find it. Without the list there is no answer, because the last two labels are wrong for names such as `bbc.co.uk` and a
/// domain rule built from them would cover every site under `co.uk`. Names that are themselves a public suffix, single labels
/// and IP literals have none.
public enum RegistrableDomain {
    private static let list = Mutex(DeferredSuffixList(list: nil))

    /// The list a test installs for its own scope only (`RegistrableDomain.$scoped.withValue(Scope(list: ...))`), including no list at all. It
    /// follows the task that set it and the tasks that task starts, so tests running side by side each see their own. The app never sets it.
    struct Scope: Sendable { let list: PublicSuffixList? }
    @TaskLocal static var scoped: Scope?
    private static var current: PublicSuffixList? {
        if let scoped { return scoped.list }
        return list.withLock { $0 }.list
    }

    public static var usesPublicSuffixList: Bool { current != nil }

    /// Installs the pinned list, only when its resource is present. It is read at the first question about a name, not here. `Bundle.module`
    /// aborts the process when the resource bundle is missing, so existence is checked first. A packaged app carries the list in its main bundle.
    public static func loadBundledIfAvailable() {
        let main = Bundle.main
        let spmBundle = main.bundleURL.appendingPathComponent("OpenConnectionMonitor_TrafficStats.bundle")
        let inResources = main.url(forResource: "public_suffix_list", withExtension: "dat") != nil
        guard inResources || FileManager.default.fileExists(atPath: spmBundle.path) else { return }
        list.withLock { $0 = DeferredSuffixList { PublicSuffixList.bundled } }
    }

    /// Whether sites of different owners lie directly below `name` (`co.uk`). False without the list.
    static func isPublicSuffix(_ name: String) -> Bool { current?.isPublicSuffix(name) ?? false }

    public static func of(_ host: String) -> String? {
        current?.registrableDomain(of: host)
    }
}

/// A list that is read when it is first asked for: about 1.5 MB, which a run that only sits in the menu bar never needs. Safe from any thread;
/// whoever asks while it is read waits for it.
final class DeferredSuffixList: Sendable {
    private enum State: Sendable {
        case unread(@Sendable () -> PublicSuffixList?)
        case read(PublicSuffixList?)
    }
    private let state: Mutex<State>

    init(_ load: @escaping @Sendable () -> PublicSuffixList?) { state = Mutex(.unread(load)) }
    init(list: PublicSuffixList?) { state = Mutex(.read(list)) }

    var list: PublicSuffixList? {
        state.withLock {
            switch $0 {
            case .read(let list): return list
            case .unread(let load):
                let list = load()
                $0 = .read(list)
                return list
            }
        }
    }
}
