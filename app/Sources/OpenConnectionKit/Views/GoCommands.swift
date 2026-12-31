import SwiftUI

extension FocusedValues {
    /// The window in front shows the Map: as a page of the main window, or in a window of its own.
    @Entry var mapIsPage: Bool?
}

/// What the Map's toolbar shows and hides, in the View menu with the keys.
struct MapCommands: Commands {
    @FocusedValue(\.mapIsPage) private var isPage
    @Bindable var monitor: MonitorScreenModel
    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Toggle("World Map", isOn: Binding(get: { monitor.centre == .map }, set: { monitor.setMapShown($0) })).keyboardShortcut("l", modifiers: .command)
                .disabled(isPage == nil)
            Toggle("Connection Log", isOn: Binding(get: { monitor.centre == .log }, set: { monitor.setLogShown($0) }))
                .keyboardShortcut("g", modifiers: .command).disabled(isPage == nil)
            Toggle("Traffic Chart", isOn: (isPage == false ? $monitor.window : $monitor.page).showsChart.moving(.standard))
                .keyboardShortcut("t", modifiers: .command).disabled(isPage == nil)
            Divider()
        }
    }
}

/// The pages of the main window in the menu bar, each with a number key.
struct GoCommands: Commands {
    let navigator: Navigator
    private struct Page: Identifiable {
        let name: LocalizedStringKey
        let section: MainSection
        let key: Character
        var id: Character { key }
    }
    private static let pages: [Page] = [
        Page(name: "Home", section: .home, key: "1"), Page(name: "Map", section: .activity, key: "2"), Page(name: "Apps", section: .apps, key: "3"),
        Page(name: "Blocking", section: .blocklists, key: "4"), Page(name: "Profiles", section: .profiles, key: "5"),
        Page(name: "Rules", section: .rules, key: "6"), Page(name: "History", section: .destinations, key: "7"),
        Page(name: "DNS", section: .dns, key: "8"), Page(name: "System", section: .status, key: "9")
    ]
    var body: some Commands {
        CommandMenu("Go") {
            Button("Back") { navigator.open(.back) }.keyboardShortcut("[", modifiers: .command).disabled(navigator.trail.back.isEmpty)
            Button("Forward") { navigator.open(.forward) }.keyboardShortcut("]", modifiers: .command).disabled(navigator.trail.ahead.isEmpty)
            Divider()
            ForEach(Self.pages) { page in
                Button(page.name) { navigator.open(.page(page.section)) }.keyboardShortcut(KeyEquivalent(page.key), modifiers: .command)
            }
        }
    }
}
