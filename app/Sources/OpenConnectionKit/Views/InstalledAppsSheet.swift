import SwiftUI
import PolicyCore
import PolicyWire

/// The signed apps in Applications, with the ones that already have an allow rule left out. Signed apps start ticked,
/// unsigned or ad hoc ones unticked; each ticked app gets an allow rule for any server.
struct InstalledAppsSheet: View {
    @Environment(Simulation.self) private var simulation
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    struct Candidate: Identifiable {
        let id: String
        let name: String
        let executable: String
        let signature: CodeSignatureInfo?
        var chosen: Bool
    }
    @State private var apps: [Candidate] = []
    @State private var loading = true
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow Apps Already Installed").font(.headline)
            Text("Each ticked app may connect to any server without asking. Block rules and blocklists still apply.").font(.callout).foregroundStyle(.secondary)
            if loading {
                ProgressView("Reading signatures…").frame(maxWidth: .infinity, minHeight: 200)
            } else if apps.isEmpty {
                Text("Every app in Applications already has an allow rule.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List($apps) { $app in
                    Toggle(isOn: $app.chosen) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: app.name)
                            Text(verbatim: app.signature?.signerDescription ?? tr("Not signed")).font(.caption).foregroundStyle(
                                InstalledAppsAllowing.startsChosen(app.signature) ? .secondary : Theme.ask)
                        }
                    }
                }.frame(minHeight: 260)
            }
            if let problem { Text(verbatim: problem).font(.caption).foregroundStyle(Theme.deny) }
            HStack {
                Text("\(apps.filter(\.chosen).count) of \(apps.count) ticked").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Allow \(apps.filter(\.chosen).count) Apps") { allow() }.keyboardShortcut(.defaultAction).disabled(apps.allSatisfy { !$0.chosen })
            }
        }
        .padding(Theme.Spacing.pt16).frame(width: 520, height: 460)
        .task { await load() }
    }
    private func load() async {
        let covered = Set(repository.rules.filter { $0.action == .allow && $0.destination == nil && $0.helper == nil }.compactMap { $0.process?.path })
        let found = await Task.detached(priority: .userInitiated) { () -> [(String, String, String)] in
            var out: [(String, String, String)] = []
            for dir in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
                    if let exe = Bundle(url: url)?.executableURL?.path { out.append((url.path, (name as NSString).deletingPathExtension, exe)) }
                }
            }
            return out
        }.value
        var list: [Candidate] = []
        for (bundle, name, exe) in found where !covered.contains(exe) {
            let sig = await CodeSignatureInfo.load(path: exe)
            list.append(Candidate(id: bundle, name: name, executable: exe, signature: sig, chosen: InstalledAppsAllowing.startsChosen(sig)))
        }
        apps = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        loading = false
    }
    private func allow() {
        let outcome = InstalledAppsAllowing.run(apps) { chosen in
            let rules = chosen.map { app -> Rule in
                var r = Rule(id: UUID().uuidString, action: .allow)
                r.process = IdentityPattern(path: app.executable, codeIdentifier: app.signature?.identifier, teamIdentifier: app.signature?.teamIdentifier)
                r.notes = tr("Allowed as an app installed before OpenConnection.")
                return r
            }
            _ = try repository.add(rules, approved: true)
        }
        // Apps that got their rule leave the list, so pressing Allow again after a failure does not add a second rule for them.
        apps = outcome.remaining
        simulation.refresh()
        if let error = outcome.error { problem = String(describing: error) } else { dismiss() }
    }
}

/// Adds the allow rules of the ticked apps in one save: all of them or none (BUG-CFG-05). After a failure no app has a rule yet,
/// so every app stays in the sheet.
enum InstalledAppsAllowing {
    /// A signed app (by a developer or by Apple itself) starts ticked; an unsigned or ad hoc one does not.
    static func startsChosen(_ signature: CodeSignatureInfo?) -> Bool { signature?.signer != nil || signature?.platformBinary == true }
    static func run(
        _ apps: [InstalledAppsSheet.Candidate], add: ([InstalledAppsSheet.Candidate]) throws -> Void
    ) -> (remaining: [InstalledAppsSheet.Candidate], error: Error?) {
        let chosen = apps.filter(\.chosen)
        do { try add(chosen) } catch { return (apps, error) }
        return (apps.filter { !$0.chosen }, nil)
    }
}
