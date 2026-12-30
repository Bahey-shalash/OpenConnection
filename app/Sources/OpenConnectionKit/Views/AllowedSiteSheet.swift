import SwiftUI
import PolicyCore

/// Leaves a site out of the blocklists: which name, in which lists, in which profile and until when.
struct AllowedSiteSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(Simulation.self) private var simulation
    @Environment(\.dismiss) private var dismiss
    @Environment(ChangeHistory.self) private var history
    @FocusState private var nameFocused: Bool
    @State private var name = ""
    @State private var includesSubdomains = false
    /// The lists that still block the site.
    @State private var keptLists: Set<String> = []
    @State private var profile: String?
    @State private var ends = false
    @State private var end = Date.distantPast
    @State private var problem: String?

    var body: some View {
        SheetPage(
            "Allow a Site Anyway", text: "The lists you choose no longer block this site, for any app. Your own rules and “Block Everything” still count.",
            problem: problem ?? invalid
        ) {
            CardSection {
                RowField("Site", prompt: "login.example.com", text: $name).focused($nameFocused)
                RowSwitch("And everything under it", isOn: $includesSubdomains)
                if !repository.profiles.isEmpty {
                    ValueRow("Holds") {
                        Picker("Holds", selection: $profile) {
                            Text("Always").tag(String?.none)
                            ForEach(repository.shownProfiles, id: \.id) { p in Text(verbatim: tr("while %@ is in use", p.name)).tag(String?.some(p.id)) }
                        }.labelsHidden().fixedSize()
                    }
                }
                RowSwitch("Ends by itself", isOn: $ends.moving(.standard))
                if ends { ValueRow("End") { DatePicker("End", selection: $end, in: repository.now...).labelsHidden() } }
            }
            if repository.blocklists.count > 1 { lists }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Allow", action: allow).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid || chosen.isEmpty)
        }
        .onAppear {
            end = repository.now.addingTimeInterval(86_400)
            nameFocused = true
        }
        .onChange(of: name) { problem = nil }
    }
    private var valid: Bool { SiteEntry.host(in: name).map { !IPAddressSyntax.isValid($0) } ?? false }
    /// Said while the person types.
    private var invalid: String? { name.isEmpty || valid ? nil : tr("Enter the name of a site, like example.com.") }
    /// Scrolls once the lists would make the sheet taller than a small screen.
    private var lists: some View {
        ScrollView {
            CardSection("Lists That Leave It Alone") {
                ForEach(repository.shownBlocklists, id: \.id) { list in RowSwitch(repository.groupName(list.id), isOn: included(list.id)) }
            }
        }
        .frame(height: min(220, CGFloat(repository.blocklists.count) * 36 + 30))
    }
    private var chosen: Set<String> { Set(repository.blocklists.map(\.id)).subtracting(keptLists) }
    private func included(_ id: String) -> Binding<Bool> {
        Binding(get: { !keptLists.contains(id) }, set: { if $0 { keptLists.remove(id) } else { keptLists.insert(id) } })
    }
    private func allow() {
        do {
            let site = SiteEntry.host(in: name) ?? name
            try history.perform(tr("Allow Site"), saying: tr("%@ allowed", site)) {
                try repository.allowSite(name, includesSubdomains: includesSubdomains, lists: chosen, profiles: profile.map { [$0] }, until: ends ? end : nil)
            }
            simulation.refresh()
            dismiss()
        } catch { problem = errorText(error) }
    }
}
