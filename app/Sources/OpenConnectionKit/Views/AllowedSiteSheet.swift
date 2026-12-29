import SwiftUI
import PolicyCore

/// Leaves a site out of the blocklists: which name, in which lists, in which profile and until when.
struct AllowedSiteSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(Simulation.self) private var simulation
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var includesSubdomains = false
    /// The lists that still block the site.
    @State private var keptLists: Set<String> = []
    @State private var profile: String?
    @State private var ends = false
    @State private var end = Date.distantPast
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Allow a Site Anyway").font(.title3.weight(.semibold))
            Text("The lists you choose no longer block this site, for any app. Your own rules and “Block Everything” still count.").foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Site", text: $name, prompt: Text(verbatim: "login.example.com"))
                Toggle("And everything under it", isOn: $includesSubdomains)
                if repository.blocklists.count > 1 {
                    Section("Lists") {
                        ForEach(repository.blocklists, id: \.id) { list in
                            Toggle(repository.groupName(list.id), isOn: included(list.id))
                        }
                    }
                }
                if !repository.profiles.isEmpty {
                    Picker("Holds", selection: $profile) {
                        Text("Always").tag(String?.none)
                        ForEach(repository.profiles, id: \.id) { p in Text(verbatim: tr("while %@ is in use", p.name)).tag(String?.some(p.id)) }
                    }
                }
                Toggle("Ends by itself", isOn: $ends)
                if ends { DatePicker("End", selection: $end, in: repository.now...) }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden).frame(maxHeight: 360)
            if let problem { Text(verbatim: problem).foregroundStyle(Theme.deny).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Allow", action: allow).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(name.isEmpty || chosen.isEmpty)
            }
        }
        .padding(Theme.Spacing.pt20).frame(width: 460)
        .onAppear { end = repository.now.addingTimeInterval(86_400) }
    }
    private var chosen: Set<String> { Set(repository.blocklists.map(\.id)).subtracting(keptLists) }
    private func included(_ id: String) -> Binding<Bool> {
        Binding(get: { !keptLists.contains(id) }, set: { if $0 { keptLists.remove(id) } else { keptLists.insert(id) } })
    }
    private func allow() {
        do {
            try repository.allowSite(name, includesSubdomains: includesSubdomains, lists: chosen, profiles: profile.map { [$0] }, until: ends ? end : nil)
            simulation.refresh()
            dismiss()
        } catch { problem = ServiceText.describe(error: error) }
    }
}
