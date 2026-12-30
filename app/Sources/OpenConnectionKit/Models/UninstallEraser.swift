import FileSystemPort
import Foundation

/// What the app itself leaves in the person's Library: its folder (the saved rules, the list of places, backups), its caches and its preferences.
public struct AppTraces: Sendable {
    let folders: [URL]
    /// The preferences domain, nil to leave the preferences alone.
    let preferences: String?
    let fileSystem: any FileSystem

    public init(folders: [URL], preferences: String?, fileSystem: any FileSystem) {
        self.folders = folders
        self.preferences = preferences
        self.fileSystem = fileSystem
    }

    /// Returns what could not be removed.
    @discardableResult func erase() -> [URL] {
        if let preferences { UserDefaults.standard.removePersistentDomain(forName: preferences) }
        return folders.filter { folder in
            do {
                try fileSystem.remove(folder)
                return false
            } catch { return true }
        }
    }
}

/// An uninstall that leaves nothing behind. The service can only erase its own files itself, as the last thing it does, so the order of the steps
/// is: the history now, the word to the service right before macOS removes it, and the app's own files once it is gone.
@MainActor final class UninstallEraser {
    private let history: HistoryEraser
    private let traces: AppTraces
    private var ordered = false
    /// The service went away with the word to erase itself, so the app writes nothing any more.
    private(set) var hasErased = false

    init(history: HistoryEraser, traces: AppTraces) {
        self.history = history
        self.traces = traces
    }

    /// Returns why nothing can be erased, or nil.
    func begin() async -> String? {
        ordered = false
        guard await history.erase() == nil else { return nil }
        return tr("Nothing was removed, because the data could not be erased. %@", history.mirror.syncMessage ?? "")
    }
    /// Returns why the service has to stay, or nil.
    func orderFromService() async -> String? {
        if let reason = await history.mirror.eraseEverythingOnRemoval() {
            return tr("The background service stays, because its data could not be erased. Uninstall again. %@", reason)
        }
        ordered = true
        return nil
    }
    func finish(serviceIsGone: Bool) {
        // Connections went on while macOS asked about the removal, and the app kept listing their places.
        history.forgetHere()
        guard ordered, serviceIsGone else { return }
        hasErased = true
        eraseTraces()
    }
    func eraseTraces() { traces.erase() }
}
