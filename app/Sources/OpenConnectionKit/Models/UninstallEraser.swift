import FileSystemPort
import Foundation
import PolicyWire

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

/// An uninstall that leaves nothing behind. The service can only erase its own files itself, as the last thing it does. So it gets the word right
/// before macOS removes it, and the app's own files go once it is gone. Until then nothing is deleted: the person can still say no to macOS.
@MainActor final class UninstallEraser {
    private let history: HistoryEraser
    private let traces: AppTraces
    /// Where the service keeps its files. The app can see the folder, not what is in it.
    private let serviceFolder: URL
    private var ordered = false
    /// The service went away with the word to erase itself, so the app writes nothing any more.
    private(set) var hasErased = false

    init(history: HistoryEraser, traces: AppTraces, serviceFolder: URL = URL(fileURLWithPath: ServiceNames.dataFolder)) {
        self.history = history
        self.serviceFolder = serviceFolder
        self.traces = traces
    }

    /// Returns why nothing can be erased, or nil. Telling the service to keep its data changes nothing, and shows that it answers and listens to
    /// this person.
    func begin() async -> String? {
        guard let reason = await history.mirror.setErasesOnRemoval(false) else { return nil }
        return tr("Nothing was removed, because the data could not be erased. %@", reason)
    }
    /// Returns why the service has to stay, or nil.
    func orderFromService() async -> String? {
        if let reason = await history.mirror.setErasesOnRemoval(true) {
            return tr("The background service stays, because its data could not be erased. Uninstall again. %@", reason)
        }
        ordered = true
        return nil
    }
    /// Returns what is still there, or nil.
    func finish(serviceIsGone: Bool) async -> String? {
        guard ordered else { return nil }
        guard serviceIsGone else {
            await takeBackOrder()
            return nil
        }
        ordered = false
        history.forgetHere()
        hasErased = true
        var left = traces.erase()
        if traces.fileSystem.exists(serviceFolder) { left.append(serviceFolder) }
        return left.isEmpty ? nil : tr("Some data could not be erased. It is still in: %@", left.map(\.path).joined(separator: ", "))
    }
    /// For a service that stays, or that macOS is about to stop for another reason. A word that could not be taken back is tried again next time.
    func takeBackOrder() async {
        if ordered, await history.mirror.setErasesOnRemoval(false) == nil { ordered = false }
    }
    /// Something is installed again, and what the app writes from now on is wanted.
    func startOver() async {
        hasErased = false
        await takeBackOrder()
    }
    func eraseTraces() { traces.erase() }
}
