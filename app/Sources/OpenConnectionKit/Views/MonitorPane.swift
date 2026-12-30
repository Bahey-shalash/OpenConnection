import SwiftUI
import PolicyCore
import PolicyWire

/// Settings > History: what is remembered, the file with every place, and how the Map shows it.
struct MonitorPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DestinationLog.self) private var destinations
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(DNSDashboardModel.self) private var dns
    @State private var confirmEraseHistory = false
    @State private var eraseMessage: String?
    @State private var newRange = ""
    @State private var confirmClearDestinations = false
    @State private var destinationsMessage: String?
    var body: some View {
        PaneScaffold(.monitor) {
            VStack(alignment: .leading, spacing: 22) {
                historySection
                destinationsSection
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
                This deletes the recorded connections, charts, places and DNS lookups of every user on this Mac, and empties the file. It cannot \
                be undone. Your rules stay.
                """
            )
        }
        .confirmationDialog("Clear the list of places?", isPresented: $confirmClearDestinations, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                destinations.clearAndSave()
                destinationsMessage = tr("The list of places was cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This empties the list and its file. New connections are recorded from now on, and recent ones that the Map still remembers can \
                come back. Your rules stay.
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
            eraseMessage = tr("%lld connections were erased.", count: Int(result.connections))
        }
    }
    private var destinationsSection: some View {
        @Bindable var store = settingsStore
        let log = destinations
        return CardSection("Places") {
            CheckBlock(
                "Keep a list of places",
                detail: """
                    One line for every app and place, kept as a file that any spreadsheet opens. The History page shows it. The 20,000 places seen \
                    last are kept, and nothing leaves this Mac.
                    """,
                isOn: $store.settings.monitor.recordDestinations)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: log.displayPath).font(.callout.monospaced()).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                let line = SettingsText.destinationFileLine(
                    rows: log.records.count, fileExists: log.fileExists, lastSaved: log.lastSaved, problem: log.lastError)
                Text(verbatim: line).font(.callout).foregroundStyle(log.lastError == nil ? Color.secondary : Theme.deny)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button("Show in Finder") {
                        if !log.showInFinder() {
                            destinationsMessage = tr("There is no file yet. It is written after the first recorded connection.")
                        }
                    }
                    Button(tr(DestinationLog.spreadsheetURL != nil ? "Open in Numbers" : "Open in Default App")) {
                        if !log.openInSpreadsheet() {
                            destinationsMessage = tr("There is no file yet. It is written after the first recorded connection.")
                        }
                    }
                    .disabled(!log.fileExists)
                    Button("Clear List…", role: .destructive) { confirmClearDestinations = true }.disabled(log.records.isEmpty && !log.fileExists)
                }
                if let destinationsMessage {
                    Text(verbatim: destinationsMessage).font(.callout).foregroundStyle(.secondary).spoken(destinationsMessage)
                }
            }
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
                    TextField("For example 10.8.0.0/16", text: $newRange).textFieldStyle(.roundedBorder).onSubmit(add)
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
