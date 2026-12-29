import SwiftUI
import PolicyCore
import PolicyWire

struct MonitorPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(DestinationLog.self) private var destinations
    @Environment(ConfigurationMirror.self) private var mirror
    @State private var confirmEraseHistory = false
    @State private var eraseMessage: String?
    @State private var newRange = ""
    @State private var confirmClearDestinations = false
    @State private var destinationsMessage: String?
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.monitor) {
            VStack(alignment: .leading, spacing: 24) {
                grid {
                    SettingsRow(label: "Group connections") {
                        Picker("Group connections", selection: $store.settings.monitor.hierarchy) {
                            ForEach(MonitorHierarchy.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Time range") {
                        Picker("Time range", selection: $store.settings.monitor.range) { ForEach(MonitorRange.allCases) { Text($0.title).tag($0) } }
                            .labelsHidden().fixedSize()
                    }
                    SettingsRow(
                        label: "Whose connections",
                        detail:
                            "The all-users view needs an administrator and “Hide my connections from other users” turned off. Otherwise the "
                            + "service sends only your own connections."
                    ) {
                        Picker("Whose connections", selection: $store.settings.monitor.userScope) {
                            ForEach(MonitorUserScope.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    SettingsRow(label: "Refresh") {
                        Stepper(value: $store.settings.monitor.refreshSeconds, in: 1...60) {
                            Text("Refresh every \(store.settings.monitor.refreshSeconds) seconds").monospacedDigit()
                        }.fixedSize()
                    }
                    Divider()
                    MonitorHotKeyRow()
                    Divider()
                    CheckRow(title: "Include local network traffic", isOn: $store.settings.monitor.includeLocalNetwork)
                    CheckRow(title: "Keep the monitor above other windows", isOn: $store.settings.monitor.floatOnTop)
                }
                historySection
                destinationsSection
                rangeEditor
            }
        }
        .confirmationDialog("Erase the connection history?", isPresented: $confirmEraseHistory, titleVisibility: .visible) {
            Button("Erase History", role: .destructive) { eraseHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This deletes the recorded connections, charts and destinations of every user on this Mac, and empties destinations.csv. It cannot be \
                undone. Your rules are not touched.
                """
            )
        }
        .confirmationDialog("Clear the destination list?", isPresented: $confirmClearDestinations, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                destinations.clearAndSave()
                destinationsMessage = tr("The destination list was cleared.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This forgets every recorded row and empties destinations.csv. Programs are recorded again from now on, and connections still in the \
                monitor's history can reappear. Your rules are not touched.
                """
            )
        }
    }
    private var historySection: some View {
        @Bindable var store = settingsStore
        return CardSection("Connection History") {
            VStack(alignment: .leading, spacing: 4) {
                OnOffSwitch(title: "Record connection history", isOn: $store.settings.monitor.recordHistory)
                Text(
                    """
                    Keeps which program connected to which server, for the monitor, the map and the destination list. Off: nothing that names a \
                    program or a server is saved, destinations.csv included, and the monitor shows live connections only until the next restart. \
                    The traffic totals and each rule's last use are still kept, and what was recorded before stays.
                    """
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Erase History…") { confirmEraseHistory = true }.disabled(!mirror.isRemote || mirror.serviceAway)
                if let eraseMessage { Text(verbatim: eraseMessage).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
    private func eraseHistory() {
        Task {
            guard let result = await mirror.eraseHistory() else {
                eraseMessage = mirror.syncMessage
                return
            }
            destinations.clearAndSave()
            eraseMessage = tr("%lld connections were erased.", result.connections)
        }
    }
    private var destinationsSection: some View {
        @Bindable var store = settingsStore
        let log = destinations
        return CardSection("Destinations") {
            VStack(alignment: .leading, spacing: 4) {
                OnOffSwitch(title: "Record destinations", isOn: $store.settings.monitor.recordDestinations)
                Text(
                    """
                    Keeps one row for every program and server it connected to in a CSV file that any spreadsheet opens: first and last time seen, \
                    connections, data and the verdict. Review it in the Destinations list, where you can block servers for every program. Nothing leaves \
                    this Mac.
                    """
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("File location").font(.callout).foregroundStyle(.secondary)
                Text(verbatim: log.displayPath).font(.body.monospaced()).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                let line = SettingsText.destinationFileLine(
                    rows: log.records.count, fileExists: log.fileExists, lastSaved: log.lastSaved, problem: log.lastError)
                Text(verbatim: line).font(.callout).foregroundStyle(log.lastError == nil ? Color.secondary : Theme.deny)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button("Show in Finder") {
                        if !log.showInFinder() {
                            destinationsMessage = tr("There is no destinations file yet. It is written once a connection has been recorded.")
                        }
                    }
                    Button(tr(DestinationLog.spreadsheetURL != nil ? "Open in Numbers" : "Open in Default App")) {
                        if !log.openInSpreadsheet() {
                            destinationsMessage = tr("There is no destinations file yet. It is written once a connection has been recorded.")
                        }
                    }
                    .disabled(!log.fileExists)
                    Button("Clear…", role: .destructive) { confirmClearDestinations = true }.disabled(log.records.isEmpty && !log.fileExists)
                }
                if let destinationsMessage { Text(verbatim: destinationsMessage).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
    private var rangeEditor: some View {
        @Bindable var store = settingsStore
        let valid = AppSettings.validRange(newRange)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Additional IP ranges in the local network").font(.headline).foregroundStyle(.secondary).padding(.leading, Theme.Spacing.pt4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                if store.settings.monitor.additionalLocalRanges.isEmpty {
                    Text("No additional ranges.").foregroundStyle(.secondary).padding(.vertical, Theme.Spacing.pt9)
                }
                ForEach(store.settings.monitor.additionalLocalRanges, id: \.self) { range in
                    HStack {
                        Text(verbatim: range).font(.body.monospaced())
                        Spacer()
                        Button {
                            store.settings.monitor.additionalLocalRanges.removeAll { $0 == range }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(range)"))
                    }.padding(.vertical, Theme.Spacing.pt6)
                    Divider()
                }
                HStack {
                    TextField("For example 10.8.0.0/16", text: $newRange).textFieldStyle(.roundedBorder).onSubmit(add)
                    Button("Add", action: add).disabled(!valid)
                }.padding(.vertical, Theme.Spacing.pt9)
                if !newRange.isEmpty && !valid { Text("Invalid address range.").font(.caption).foregroundStyle(.red).padding(.bottom, Theme.Spacing.pt8) }
            }
            .padding(.horizontal, Theme.Spacing.pt12).frame(maxWidth: 560, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            Note("Addresses in these ranges count as local network. The service checks each entry when it is saved and re-evaluates waiting alerts.").padding(
                .leading, 4)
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
