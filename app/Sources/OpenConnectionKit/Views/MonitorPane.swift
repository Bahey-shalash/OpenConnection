import SwiftUI
import PolicyCore
import PolicyWire

/// Settings > History: what is remembered, when it is erased, and how the Map shows it.
struct MonitorPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DestinationLog.self) private var destinations
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(DNSDashboardModel.self) private var dns
    @State private var confirmEraseHistory = false
    @State private var eraseMessage: String?
    @State private var newRange = ""
    var body: some View {
        PaneScaffold(.monitor) {
            VStack(alignment: .leading, spacing: 22) {
                historySection
                mapSection
                rangeEditor
            }
        }
        .confirmationDialog("Erase the connection history?", isPresented: $confirmEraseHistory, titleVisibility: .visible) {
            Button("Erase History", role: .destructive) { eraseHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This deletes the recorded connections, charts, places and DNS lookups of every user on this Mac, and any places file an older \
                version left. It cannot be undone. Your rules stay.
                """
            )
        }
    }
    private var historySection: some View {
        @Bindable var store = settingsStore
        return CardSection("History") {
            CheckBlock(
                "Remember what my apps connect to",
                detail: """
                    For the Map and the History page. When this is off, no app or place is saved; only totals and when a rule was last used. What \
                    was recorded before stays until you erase it.
                    """,
                isOn: $store.settings.monitor.recordHistory)
            HStack {
                Button("Erase History…") { confirmEraseHistory = true }.disabled(!mirror.isRemote || mirror.serviceAway)
                if let eraseMessage {
                    Text(verbatim: eraseMessage).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).spoken(eraseMessage)
                }
            }
        }
    }
    private var mapSection: some View {
        @Bindable var store = settingsStore
        return CardSection("Map") {
            ValueRow("Group connections") {
                Picker("Group connections", selection: $store.settings.monitor.hierarchy) {
                    ForEach(MonitorHierarchy.allCases) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
            }
            ValueRow("Time range") {
                Picker("Time range", selection: $store.settings.monitor.range) { ForEach(MonitorRange.allCases) { Text($0.title).tag($0) } }
                    .labelsHidden().fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                ValueRow("Whose connections") {
                    Picker("Whose connections", selection: $store.settings.monitor.userScope) {
                        ForEach(MonitorUserScope.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Note("Seeing all users needs an administrator, and “Hide my connections from other users” must be off.")
            }
            Stepper(value: $store.settings.monitor.refreshSeconds, in: 1...60) {
                Text("Refresh every \(store.settings.monitor.refreshSeconds) seconds").monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            }
            CheckBlock("Include local network traffic", isOn: $store.settings.monitor.includeLocalNetwork)
            CheckBlock("Keep the Map window in front", isOn: $store.settings.monitor.floatOnTop)
        }
    }
    private func eraseHistory() {
        Task {
            guard let result = await HistoryEraser(mirror: mirror, destinations: destinations, dns: dns).erase() else {
                eraseMessage = mirror.syncMessage
                return
            }
            // After a start afresh from damaged files there was nothing to count.
            eraseMessage = result.connections == 0 ? tr("The history was erased.") : tr("%lld connections were erased.", count: Int(result.connections))
        }
    }
    private var rangeEditor: some View {
        @Bindable var store = settingsStore
        let valid = LocalRangeEntry.accepted(newRange, existing: store.settings.monitor.additionalLocalRanges) != nil
        return CardSection("Local Network") {
            Note("Addresses in these ranges count as your local network, for example the devices behind a VPN.")
            if store.settings.monitor.additionalLocalRanges.isEmpty { EmptyRow("Nothing added. Your own network is always included.") }
            ForEach(store.settings.monitor.additionalLocalRanges, id: \.self) { range in
                HStack {
                    Text(verbatim: range).font(.body.monospaced())
                    Spacer()
                    Button {
                        store.settings.monitor.additionalLocalRanges.removeAll { $0 == range }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(range)")).help("Remove")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField("For example 10.8.0.0/16", text: $newRange).accessibilityLabel("Addresses").textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("Add", action: add).disabled(!valid)
                }
                if let problem = LocalRangeEntry.problem(newRange, existing: store.settings.monitor.additionalLocalRanges) {
                    Text(verbatim: problem).font(.caption).foregroundStyle(Theme.deny)
                }
            }
        }
    }
    private func add() {
        let ranges = settingsStore.settings.monitor.additionalLocalRanges
        if let accepted = LocalRangeEntry.accepted(newRange, existing: ranges) {
            settingsStore.settings.monitor.additionalLocalRanges.append(accepted)
            newRange = ""
        }
    }
}
