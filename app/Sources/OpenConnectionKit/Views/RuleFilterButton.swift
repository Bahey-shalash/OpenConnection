import SwiftUI
import PolicyCore

private func membership<T: Hashable & Sendable>(_ set: Binding<Set<T>>, _ value: T) -> Binding<Bool> {
    let box = set
    return Binding(get: { box.wrappedValue.contains(value) }, set: { on in if on { box.wrappedValue.insert(value) } else { box.wrappedValue.remove(value) } })
}

/// The toolbar's filter: one labelled control instead of four unlabelled icon toggles; the scope bar already picks the list.
struct RuleFilterButton: View {
    @Binding var filter: RuleFilter
    let verdicts: [Action]
    @State private var showFilters = false

    var body: some View {
        Button {
            showFilters.toggle()
        } label: {
            Label(
                filter.isActive ? tr("Filtered") : tr("Filter"),
                systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
            ).labelStyle(.titleAndIcon)
        }
        .help("Show only some rules: by decision, direction, user, kind of app or place")
        .popover(isPresented: $showFilters, arrowEdge: .bottom) { RuleFilterList(filter: $filter, verdicts: verdicts) }
    }
}

private struct RuleFilterList: View {
    @Binding var filter: RuleFilter
    let verdicts: [Action]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("Decision and Direction")
            if verdicts.contains(.allow) {
                Toggle(isOn: membership($filter.verdicts, .allow)) { Label("Allowing rules", systemImage: "checkmark.circle") }
            }
            if verdicts.contains(.deny) {
                Toggle(isOn: membership($filter.verdicts, .deny)) { Label("Blocking rules", systemImage: "xmark.circle") }
            }
            Toggle(isOn: membership($filter.directions, .incoming)) { Label("Incoming connections", systemImage: "arrow.down.left.circle") }
            divider
            heading("User")
            ForEach(RuleOwnerKind.allCases, id: \.self) { k in Toggle(isOn: membership($filter.owners, k)) { Label(k.title, systemImage: k.symbol) } }
            divider
            heading("Kind of App")
            ForEach(RuleProcessKind.allCases, id: \.self) { k in
                Toggle(isOn: membership($filter.processKinds, k)) { Label(k.title, systemImage: k.symbol) }
            }
            divider
            heading("Server")
            ForEach([DestinationKind.any, .domain, .host, .ip], id: \.self) { k in Toggle(k.title, isOn: membership($filter.servers, k)) }
            divider
            Button("Reset Filters") { filter = RuleFilter() }.disabled(!filter.isActive)
        }
        .toggleStyle(.checkbox).padding(Theme.Spacing.pt14).frame(minWidth: 230)
        .accessibilityElement(children: .contain).accessibilityLabel("Filter")
    }
    private func heading(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
    private var divider: some View { Divider().padding(.vertical, Theme.Spacing.pt2) }
}
