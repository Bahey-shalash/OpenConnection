import SwiftUI
import PolicyCore

/// The monitor's inspector: the selected row, else the places clicked on the map, else the summary of what shows.
struct MonitorInspector: View {
    @Environment(MonitorScreenModel.self) private var monitor
    let row: MonitorRow?
    @Binding var collapsed: Set<String>
    /// Clears the row selection.
    let showSummary: () -> Void
    /// Selects the row of this name in the list.
    let open: (MonitorRow) -> Void

    var body: some View {
        if let row {
            MonitorRowInspector(row: row, collapsed: $collapsed, showSummary: showSummary)
        } else if monitor.geo.hasSelection {
            MonitorPlaceInspector(collapsed: $collapsed, open: open)
        } else {
            MonitorSummaryInspector(collapsed: $collapsed, open: open)
        }
    }
}

/// A titled part of the inspector that the bar over it opens and closes.
private struct InspectorSection<Content: View>: View {
    let title: String
    @Binding var collapsed: Set<String>
    @ViewBuilder let content: () -> Content
    init(_ title: String, collapsed: Binding<Set<String>>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        _collapsed = collapsed
        self.content = content
    }
    var body: some View {
        let isOpen = Binding(get: { !collapsed.contains(title) }, set: { if $0 { collapsed.remove(title) } else { collapsed.insert(title) } })
        VStack(alignment: .leading, spacing: 8) {
            SectionBar(title: title, expanded: isOpen)
            if isOpen.wrappedValue {
                VStack(alignment: .leading, spacing: 8) { content() }.padding(.horizontal, Theme.Spacing.pt6).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// One process or domain in a "top" list. A click shows it in the connection list; the button beside it allows and blocks.
private struct MonitorTopRow: View {
    @Environment(SettingsStore.self) private var settingsStore
    let row: MonitorRow
    let open: (MonitorRow) -> Void
    @State private var isHovered = false
    @FocusState private var rowFocused: Bool
    @FocusState private var menuFocused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Button {
                open(row)
            } label: {
                figures.contentShape(Rectangle())
            }
            .buttonStyle(PressableRow()).carries(row.carried).accessibilityHint(Text("Shows it in the list"))
            .focused($rowFocused)
            Menu {
                MonitorRowMenu(row: row)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().shownOnHover(isHovered, hasFocus: rowFocused || menuFocused).focused($menuFocused)
            .accessibilityLabel(Text(verbatim: tr("More for %@", row.title)))
        }
        .contextMenu { MonitorRowMenu(row: row) }.onHover { isHovered = $0 }
    }
    private func amount(bits: Bool) -> String {
        if row.isAmountUnknown { return tr("Amount not known") }
        return String(format: tr("%@ down, %@ up"), ByteFormat.string(row.received, bits: bits), ByteFormat.string(row.sent, bits: bits))
    }
    private var figures: some View {
        let bits = settingsStore.settings.controlCenter.rateUnit == .bits
        return HStack(spacing: 10) {
            EntityIcon(level: row.level, path: row.subtitle, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.body).lineLimit(1).truncationMode(.middle)
                Text(verbatim: amount(bits: bits)).font(.callout).foregroundStyle(.quiet).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.accessibilityElement(children: .combine)
    }
}

/// Totals, counts and the top processes and domains of what shows.
private struct MonitorSummaryInspector: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Binding var collapsed: Set<String>
    let open: (MonitorRow) -> Void

    var body: some View {
        let t = monitor.totals
        let facts = monitor.summaryFacts
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PaneHeader(
                    symbol: "list.bullet", title: tr("Summary"), subtitle: tr("%lld apps, %@", count: facts.processes, tr("%lld sites", count: facts.domains)),
                    padded: false)
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: t.sent)
                    TrafficCapsule(direction: .received, bytes: t.received)
                }
                connections(blocked: t.denied, facts)
                if !monitor.geo.markers.isEmpty {
                    InspectorSection("Places", collapsed: $collapsed) { GeoPlacesList() }
                }
                InspectorSection("Statistics", collapsed: $collapsed) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Busiest Apps").font(.callout).foregroundStyle(.quiet).accessibilityAddTraits(.isHeader)
                        if facts.topProcesses.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.quiet) }
                        ForEach(facts.topProcesses) { MonitorTopRow(row: $0, open: open) }
                        Text("Busiest Sites").font(.callout).foregroundStyle(.quiet).accessibilityAddTraits(.isHeader).padding(.top, Theme.Spacing.pt6)
                        if facts.topDomains.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.quiet) }
                        ForEach(facts.topDomains) { MonitorTopRow(row: $0, open: open) }
                    }
                }
            }.padding(Theme.Spacing.pt14)
        }.alive()
    }

    private func connections(blocked: Int, _ facts: MonitorSummaryFacts) -> some View {
        InspectorSection("Connections", collapsed: $collapsed) {
            statLine("xmark.rectangle", tr("%lld blocked", blocked), active: monitor.filter == .denied) { monitor.toggleFilter(.denied) }
            if facts.unconfirmed > 0 {
                statLine("questionmark.square", tr("%lld with no result yet", facts.unconfirmed), active: false, action: nil)
            }
            statLine("arrow.down.left.circle", tr("%lld incoming", facts.incoming), active: monitor.filter == .incoming) {
                monitor.toggleFilter(.incoming)
            }
            if monitor.feed.hiddenConnections > 0 {
                statLine("eye.slash", tr("%lld hidden", monitor.feed.hiddenConnections), active: false, action: nil)
            }
            if monitor.listIsCut { CutNote() }
        }
    }

    @ViewBuilder private func statLine(_ symbol: String, _ text: String, active: Bool, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.quiet).frame(width: 26).accessibilityHidden(true)
            Text(verbatim: text).font(.title3).monospacedDigit()
            Spacer(minLength: 0)
            if active { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.accentColor) }
        }.contentShape(Rectangle())
        if let action {
            Button(action: action) { content }.buttonStyle(PressableRow()).accessibilityLabel(Text(verbatim: text)).accessibilityHint(
                tr("Shows only these connections")
            ).accessibilityAddTraits(active ? .isSelected : [])
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

/// The place or places clicked on the map: totals, the details of each and the processes that connected there.
private struct MonitorPlaceInspector: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Binding var collapsed: Set<String>
    let open: (MonitorRow) -> Void

    var body: some View {
        let geo = monitor.geo
        let facts = MonitorPlaceFacts(markers: geo.markers, selection: geo.selection, records: monitor.records)
        let chosen = facts.chosen
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // The way back stands where the eye starts.
                Button("Show All Places") { geo.clearSelection() }.buttonStyle(.link)
                PaneHeader(
                    symbol: facts.isLocalNetwork ? "house.fill" : "mappin.and.ellipse",
                    title: facts.title, subtitle: tr("%lld connections", count: facts.connections),
                    padded: false)
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: facts.sent)
                    TrafficCapsule(direction: .received, bytes: facts.received)
                }
                EarlierBytesNote(records: monitor.records)
                InspectorSection("Place", collapsed: $collapsed) {
                    ForEach(chosen) { m in
                        VStack(alignment: .leading, spacing: 4) {
                            if chosen.count > 1 { Text(m.title).font(.callout.bold()).lineLimit(1) }
                            ValueLine("Connections", "\(m.connections)")
                            ValueLine("Open now", "\(m.active)")
                            ValueLine("Allowed / blocked", "\(m.allowed) / \(m.denied)")
                            ValueLine("Last activity", m.lastSeen.formatted(date: .abbreviated, time: .standard))
                            if let lat = m.latitude, let lon = m.longitude { ValueLine("Coordinates", String(format: "%.2f, %.2f", lat, lon)) }
                        }
                    }
                }
                InspectorSection("Busiest Apps", collapsed: $collapsed) {
                    if facts.topProcesses.isEmpty { Text("No traffic recorded in this range").font(.callout).foregroundStyle(.quiet) }
                    ForEach(facts.topProcesses) { MonitorTopRow(row: $0, open: open) }
                }
                InspectorSection("Places", collapsed: $collapsed) { GeoPlacesList() }
            }.padding(Theme.Spacing.pt14)
        }.alive()
    }
}

/// Under byte counts that say more than the chart beside them.
private struct EarlierBytesNote: View {
    @Environment(MonitorScreenModel.self) private var monitor
    let records: [MonitorConnection]
    var body: some View {
        if records.beganBefore(monitor.range, now: monitor.feed.moment) {
            Text("Bytes are counted from when each connection began, also before this time range.").font(.callout).foregroundStyle(.quiet)
        }
    }
}

/// Under what is counted in a list that does not hold every connection.
private struct CutNote: View {
    var body: some View { Text("Only the most recent connections were examined.").font(.callout).foregroundStyle(.quiet) }
}

/// Under a list that stops before its end: how many are missing.
private struct MoreNote: View {
    let count: Int
    var body: some View {
        if count > 0 { Text("\(count) more…").font(.caption).foregroundStyle(.quiet) }
    }
}

/// One row of the list: its program or server, the rules, the signature, its connections and where they went.
private struct MonitorRowInspector: View {
    @Environment(MonitorScreenModel.self) private var monitor
    @Environment(MonitorActions.self) private var actions
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    @Environment(Navigator.self) private var navigator
    let row: MonitorRow
    @Binding var collapsed: Set<String>
    let showSummary: () -> Void
    /// The signatures of the app and the helper by path, which many rules name them by.
    @State private var signatures: [String: CodeSignatureInfo] = [:]

    var body: some View {
        let facts = MonitorRowFacts(row: row, records: monitor.records(for: row))
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Button(monitor.geo.hasSelection ? "Show Place" : "Show Summary", action: showSummary).buttonStyle(.link)
                HStack(spacing: 10) {
                    EntityIcon(level: row.level, path: row.subtitle, size: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).font(.title3.bold()).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            .accessibilityAddTraits(.isHeader)
                        Text("\(row.connections) connections").font(.callout).foregroundStyle(.quiet)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    TrafficCapsule(direction: .sent, bytes: row.sent)
                    TrafficCapsule(direction: .received, bytes: row.received)
                }
                EarlierBytesNote(records: monitor.records(for: row))
                if monitor.listIsCut { CutNote() }
                if row.level == .process, let path = facts.processPath ?? row.subtitle {
                    InspectorSection("App", collapsed: $collapsed) { ProcessFacts(path: path, via: row.via, userIDs: facts.userIDs) }
                } else {
                    InspectorSection("Server", collapsed: $collapsed) {
                        Fact("Name", row.title)
                        if !facts.addresses.isEmpty { Fact(facts.addresses.count == 1 ? "Address" : "Addresses", facts.addressText) }
                        if !facts.ports.isEmpty { Fact(facts.ports.count == 1 ? "Port" : "Ports", facts.portText) }
                        if let processPath = facts.processPath { Fact("App", processPath) }
                        if let via = row.via { Fact("Via", via) }
                    }
                }
                InspectorSection("Rules", collapsed: $collapsed) { rulesSection(facts) }
                if let signed = facts.signedPath { InspectorSection("Code Signature", collapsed: $collapsed) { CodeSignatureFacts(path: signed) } }
                details(facts)
                InspectorSection("Geographic Information", collapsed: $collapsed) {
                    if facts.places.isEmpty { Text("No location is known for these places.").font(.caption).foregroundStyle(.quiet) }
                    ForEach(facts.places.prefix(MonitorRowFacts.shownPlaces), id: \.name) { place in
                        HStack {
                            Label(place.name, systemImage: "mappin").font(.callout).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(place.count)").font(.callout.monospacedDigit()).foregroundStyle(.quiet)
                        }.accessibilityElement(children: .combine)
                    }
                    MoreNote(count: facts.places.count - MonitorRowFacts.shownPlaces)
                }
                Divider()
                Button("Hide Identifying Details…", role: .destructive) { monitor.pendingHide = row }.disabled(monitor.feed.busy)
                Text("Forgets the app and the sites. Only the amount of data stays.").font(.caption).foregroundStyle(.quiet)
            }.padding(Theme.Spacing.pt14)
        }.alive()
            .task(id: facts.processPath) {
                signatures = [:]
                for path in [facts.processPath, row.via].compactMap({ $0 }) { signatures[path] = await CodeSignatureInfo.load(path: path) }
            }
    }

    private func details(_ facts: MonitorRowFacts) -> some View {
        InspectorSection("Connection Details", collapsed: $collapsed) {
            Fact("Allowed / blocked", "\(row.allowed) / \(row.denied)")
            if let last = row.lastActivity { Fact("Last activity", last.formatted(date: .abbreviated, time: .standard)) }
            ForEach(Array(facts.shown)) { r in
                VStack(alignment: .leading, spacing: 1) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: r.place).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: MonitorRowFacts.detailLine(r)).font(.caption).foregroundStyle(
                            r.outcome == .denied ? AnyShapeStyle(Theme.deny) : AnyShapeStyle(.quiet))
                    }.accessibilityElement(children: .combine)
                    WhyButton(connection: r).buttonStyle(.link).font(.caption)
                    if r.host == nil || r.host == r.remoteAddress, let a = r.assertedHostname {
                        Text("The app says it goes to \(a). That is not checked.").font(.caption).foregroundStyle(Theme.ask)
                    }
                }.padding(.top, Theme.Spacing.pt2)
            }
            if facts.records.count > facts.shown.count {
                Text("\(facts.records.count - facts.shown.count) more in the connection log.").font(.caption).foregroundStyle(.quiet)
            }
        }
    }

    /// The rules that decided these connections and the rules written for this program, each with a verdict dot, then the
    /// allow and deny menus.
    @ViewBuilder private func rulesSection(_ facts: MonitorRowFacts) -> some View {
        let found = facts.rules(from: repository.rules, signatures: signatures, seen: repository.seenPrograms)
        if found.rules.isEmpty && found.missing.isEmpty { Text("No rules for these connections").font(.callout).foregroundStyle(.quiet) }
        ForEach(found.rules.prefix(MonitorRowFacts.shownRules), id: \.id) { r in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // A rule that only notifies or hides decides nothing, whatever action it carries.
                Circle().fill(r.presentation == nil ? r.action.tint : .secondary).frame(width: 8, height: 8)
                Text(verbatim: RuleSummary.describe(r)).font(.callout).lineLimit(2).opacity(r.enabled == false ? 0.5 : 1)
                    .accessibilityLabel(Text(verbatim: RuleSummary.describe(r) + (r.enabled == false ? ", " + tr("Off") : "")))
            }
        }
        MoreNote(count: found.rules.count - MonitorRowFacts.shownRules)
        if !found.missing.isEmpty {
            Text(verbatim: tr("%lld rules that no longer exist", count: found.missing.count)).font(.caption).foregroundStyle(.quiet)
        }
        FittingRow {
            HStack {
                Menu("Allow") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { actions.apply(.allow, to: row, for: d) } } }
                Menu("Block") { ForEach(VerdictDuration.allCases) { d in Button(d.title) { actions.apply(.deny, to: row, for: d) } } }
            }.fixedSize().disabled(settingsStore.editingLocked)
            Button("Show Rules") { navigator.showRules(for: row.rulesSearch) }.buttonStyle(.link).fixedSize()
        }
    }
}

/// A label and its value on two columns, as in the reference's inspector ("Path:  /Applications/…").
struct Fact: View {
    let label: String, value: String
    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // A longer label, as in German, takes the room it needs.
            Text(verbatim: tr(label) + ":").font(.caption).foregroundStyle(.quiet).lineLimit(1).fixedSize().frame(minWidth: 96, alignment: .trailing)
            Text(verbatim: value).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(
                maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Path, code identifier and user of a program. The signature is read off the main thread.
private struct ProcessFacts: View {
    let path: String
    var via: String?
    let userIDs: Set<UInt32>
    @State private var signature: CodeSignatureInfo?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Fact("Path", path)
            if let via { Fact("Via", via) }
            if let id = signature?.identifier { Fact("Code ID", [signature?.teamIdentifier, id].compactMap { $0 }.joined(separator: "\n")) }
            Fact("User", userIDs.isEmpty ? NSUserName() : userIDs.sorted().map { CodeSignatureInfo.userName($0) }.joined(separator: ", "))
        }
        .task(id: path) { signature = await CodeSignatureInfo.load(path: path) }
    }
}

/// Who signed a program, from its signature on disk.
struct CodeSignatureFacts: View {
    let path: String
    @State private var signature: CodeSignatureInfo?
    @State private var loaded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let s = signature {
                Fact("Signed by", s.signerDescription)
                if let team = s.teamIdentifier { Fact("Team", team) }
                if let id = s.identifier { Fact("Identifier", id) }
            } else if loaded {
                Text("The app is not on this Mac, so its signature cannot be read.").font(.caption).foregroundStyle(.quiet)
            }
        }
        .task(id: path) {
            signature = await CodeSignatureInfo.load(path: path)
            loaded = true
        }
    }
}
