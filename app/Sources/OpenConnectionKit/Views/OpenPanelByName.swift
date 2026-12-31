import AppKit

/// Which files an open panel offers, by the end of their name.
///
/// The panel's own `allowedContentTypes` greys out a file that was saved a moment ago: it keeps the type it saw while the file was
/// being written. That is just when somebody checks whether their backup can be loaded.
final class OpenPanelByName: NSObject, NSOpenSavePanelDelegate {
    private let endings: Set<String>
    init(endings: Set<String>) { self.endings = endings }

    /// Folders stay open to look into.
    func offers(_ url: URL) -> Bool { url.hasDirectoryPath || endings.contains(url.pathExtension.lowercased()) }
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { offers(url) }

    /// Asks for one file with one of these endings.
    @MainActor static func ask(for endings: Set<String>) -> URL? {
        let names = OpenPanelByName(endings: endings)
        let panel = NSOpenPanel()
        panel.delegate = names
        // The panel does not hold its delegate.
        return withExtendedLifetime(names) { panel.runModal() == .OK ? panel.url : nil }
    }
}
