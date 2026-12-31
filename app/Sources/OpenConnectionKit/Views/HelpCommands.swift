import SwiftUI

extension FocusedValues {
    /// Whether the explanation of the page is open, in the main window while that is in front.
    @Entry var explainsPage: Binding<Bool>?
}

/// The Help menu: what the page in front is about, and the welcome. macOS' own entry only says that there is no help.
struct HelpCommands: Commands {
    let navigator: Navigator
    @FocusedBinding(\.explainsPage) private var explainsPage
    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("About This Page") { explainsPage = true }.disabled(explainsPage == nil)
            Divider()
            Button("Welcome to OpenConnection") { navigator.open(.welcome) }
        }
    }
}
