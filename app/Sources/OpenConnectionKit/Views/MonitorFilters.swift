import SwiftUI

/// What narrows the list and the map, in words, with the one way back to everything.
struct MonitorNarrowedBar: View {
    @Environment(MonitorScreenModel.self) private var monitor
    var body: some View {
        let words = monitor.narrowedBy.joined(separator: ", ")
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(verbatim: words).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail).help(Text(verbatim: words))
            Spacer(minLength: 4)
            Button("Reset") { monitor.reset() }.buttonStyle(.link).font(.callout)
        }
        .padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt5).background(Color.accentColor.opacity(0.14), in: Capsule())
        .padding(.horizontal, Theme.Spacing.pt12).padding(.bottom, Theme.Spacing.pt6)
        .accessibilityElement(children: .contain)
    }
}

/// How the list is grouped, sorted and filtered. In a popover: as a menu it was four menus inside one.
struct MonitorFilterOptions: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(ConfigurationMirror.self) private var mirror
    var body: some View {
        @Bindable var monitor = monitor
        Form {
            Picker("Group By", selection: $monitor.hierarchy) { ForEach(MonitorHierarchy.allCases) { Text($0.title).tag($0) } }
            Picker("Sort By", selection: $monitor.sort) { ForEach(MonitorSort.allCases) { Text($0.title).tag($0) } }
            Picker("Show", selection: $monitor.filter) { ForEach(monitor.availableFilters) { Text($0.title).tag($0) } }
            if mirror.isRemote {
                Picker(
                    "Whose connections",
                    selection: Binding(
                        get: { monitor.userScope },
                        set: {
                            monitor.userScope = $0
                            Task { await monitor.refresh() }
                        })
                ) { ForEach(MonitorUserScope.allCases) { Text($0.title).tag($0) } }
                .help("The all-users view needs an administrator and “Hide my connections from other users” turned off.")
            }
            Toggle("Local Network", isOn: $monitor.includeLocalNetwork)
            Button {
                Task { await monitor.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }.disabled(!monitor.feed.hasSource || monitor.feed.busy)
        }
        .padding(Theme.Spacing.pt14).fixedSize()
    }
}
