import MapKit
import PolicyWire
import SwiftUI

/// Finds a place by name with Apple Maps search (the same service as the map tiles) and returns it as My Location.
struct PlaceSearchSheet: View {
    let choose: (AppSettings.ManualLocation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var problem: String?
    /// The words that the results belong to. Return then takes the first result instead of searching again.
    @State private var searched: String?
    /// The words of the newest search. An older one that answers later is not shown.
    @State private var asked: String?
    @State private var picked: MKMapItem?
    @FocusState private var typing: Bool
    var body: some View {
        SheetPage("Where Is This Mac?", text: "The map draws every connection from here. The place stays on this Mac.") {
            HStack {
                TextField("City or address", text: $query).accessibilityLabel("City or address").textFieldStyle(.roundedBorder).labelsHidden().focused($typing)
                    .onKeyPress(.downArrow) { move(1) }.onKeyPress(.upArrow) { move(-1) }
                Button("Search") { Task { await search() } }.disabled(words.isEmpty)
            }
            List(results, id: \.self, selection: $picked) { item in
                Button {
                    pick(item)
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: item.name ?? "").font(.body)
                        if let detail = item.placemark.title, detail != item.name {
                            Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).focusable(false)
            }
            .listStyle(.inset).accessibilityLabel("Places").frame(height: 200).clipShape(RoundedRectangle(cornerRadius: Theme.Radius.pt8))
            .replaced(when: results.isEmpty) {
                Text(verbatim: problem ?? tr("Matching places show up here.")).font(.callout).foregroundStyle(.secondary)
            }
            .motion(.quick, value: results).spoken(problem)
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Use This Place") {
                if searched == words, let choice = picked ?? results.first { pick(choice) } else { Task { await search() } }
            }
            .keyboardShortcut(.defaultAction).disabled(words.isEmpty)
        }
        .onAppear { typing = true }
    }
    private func move(_ step: Int) -> KeyPress.Result {
        guard !results.isEmpty else { return .ignored }
        let now = picked.flatMap { results.firstIndex(of: $0) } ?? 0
        let next = results[min(max(now + step, 0), results.count - 1)]
        picked = next
        // The cursor stays in the field.
        if let name = next.name { SpokenNews.sayAtOnce(name) }
        return .handled
    }
    private var words: String { query.trimmingCharacters(in: .whitespaces) }
    private func search() async {
        // The field may say something else by the time the answer comes.
        let asking = words
        asked = asking
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = asking
        request.resultTypes = [.address, .pointOfInterest]
        var found: [MKMapItem] = []
        var trouble: String?
        do {
            found = Array(try await MKLocalSearch(request: request).start().mapItems.prefix(12))
            if found.isEmpty { trouble = tr("No places found.") }
        } catch { trouble = tr("The search did not work. Check the connection, or set My Location to the map centre instead.") }
        guard asked == asking else { return }
        results = found
        problem = trouble
        searched = asking
        picked = results.first
    }
    private func pick(_ item: MKMapItem) {
        let c = item.placemark.coordinate
        choose(
            AppSettings.ManualLocation(
                latitude: c.latitude, longitude: c.longitude,
                name: item.placemark.locality ?? item.name ?? String(format: "%.2f, %.2f", c.latitude, c.longitude)))
        dismiss()
    }
}
