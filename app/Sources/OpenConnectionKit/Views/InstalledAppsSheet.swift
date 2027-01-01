import SwiftUI
import PolicyCore
import PolicyWire

/// The signed apps in Applications, with the ones a rule already decides about left out. Signed apps start ticked,
/// unsigned or ad hoc ones unticked; each ticked app gets an allow rule for any server.
struct InstalledAppsSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(\.dismiss) private var dismiss
    @Environment(ChangeHistory.self) private var history
    @Environment(SettingsStore.self) private var settings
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
    @State private var search = ""
    /// The row the arrow keys are on; Space ticks it.
    @State private var picked: String?
    private enum Field { case search, list }
    @FocusState private var focus: Field?
    var body: some View {
        SheetPage(
            "Allow Apps You Already Have", text: "Each ticked app may connect anywhere without asking. What you blocked stays blocked.", problem: problem,
            width: 520
        ) {
            if loading {
                ProgressView("Looking at your apps…").frame(maxWidth: .infinity, minHeight: 280)
            } else if apps.isEmpty {
                Text("Every app in Applications already has a rule.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 280)
            } else {
                choices
            }
        } buttons: {
            Text("\(apps.filter(\.chosen).count) of \(apps.count) ticked").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            // Return while searching must not allow every ticked app.
            Button("Allow \(apps.filter(\.chosen).count) Apps") { allow() }.buttonStyle(.borderedProminent)
                .keyboardShortcut(search.isEmpty ? .defaultAction : nil).disabled(apps.allSatisfy { !$0.chosen })
        }
        .task { await load() }
    }
    /// The search field and the apps to tick.
    @ViewBuilder private var choices: some View {
        TextField("Search apps", text: $search).accessibilityLabel("Search apps").textFieldStyle(.roundedBorder).focused($focus, equals: .search)
            .onKeyPress(.downArrow) {
                picked = apps.first { InstalledAppsAllowing.matches($0, search) }?.id
                focus = .list
                return .handled
            }
        List(selection: $picked) {
            ForEach($apps) { $app in
                if InstalledAppsAllowing.matches(app, search) {
                    Toggle(isOn: $app.chosen) {
                        HStack(spacing: 10) {
                            AppIcon(path: app.executable, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: app.name)
                                Text(verbatim: app.signature?.signerDescription ?? tr("Not signed")).font(.callout).foregroundStyle(
                                    InstalledAppsAllowing.startsChosen(app.signature) ? .secondary : Theme.ask)
                            }
                        }
                        .padding(.leading, Theme.Spacing.pt4)
                    }
                    .focusable(false)
                    .tag(app.id)
                }
            }
        }
        .accessibilityLabel("Apps").frame(height: 280).focused($focus, equals: .list)
        .onKeyPress(.space) { InstalledAppsAllowing.toggle(picked, in: &apps, search: search) ? .handled : .ignored }
        // The row that has the keyboard is not read again when its tick changes.
        .onChange(of: apps.map(\.chosen)) { before, now in
            guard before.count == now.count, let changed = zip(before, now).first(where: { $0 != $1 }) else { return }
            SpokenNews.say(SpokenNews.sentences([changed.1 ? tr("On") : tr("Off"), tr("%lld of %lld ticked", now.filter { $0 }.count, now.count)]))
        }
    }
    private func load() async {
        let found = await Task.detached(priority: .userInitiated) { () -> [(String, String, String)] in
            var out: [(String, String, String)] = []
            for dir in ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".app") {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent(name)
                    if let exe = InstalledAppsAllowing.program(ofAppAt: url) { out.append((url.path, (name as NSString).deletingPathExtension, exe)) }
                }
            }
            return out
        }.value
        let rules = repository.rules.individual.filter { $0.process != nil }
        var list: [Candidate] = []
        for (bundle, name, exe) in found {
            let sig = await CodeSignatureInfo.load(path: exe)
            let subject = AppSubject(path: exe, signature: sig).recognised(as: repository.seenPrograms[exe])
            guard !InstalledAppsAllowing.isDecided(subject, by: rules, groups: repository.groups, now: repository.now) else { continue }
            list.append(Candidate(id: bundle, name: name, executable: exe, signature: sig, chosen: InstalledAppsAllowing.startsChosen(sig)))
        }
        apps = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        Motion.run(.standard) { loading = false }
        await Task.yield()  // the field is there only now
        focus = .search
    }
    private func allow() {
        let outcome = InstalledAppsAllowing.run(apps) { chosen in
            let rules = chosen.map {
                InstalledAppsAllowing.rule(for: $0, seen: repository.seenPrograms[$0.executable], pathOnly: settings.settings.alert.preferPathBasedRules)
            }
            _ = try history.perform(tr("Allow Apps"), saying: tr("%lld apps allowed", count: rules.count)) { try repository.add(rules, approved: true) }
        }
        // Apps that got their rule leave the list, so pressing Allow again after a failure does not add a second rule for them.
        apps = outcome.remaining
        if let error = outcome.error { problem = errorText(error) } else { dismiss() }
    }
}

/// Adds the allow rules of the ticked apps in one save: all of them or none (BUG-CFG-05). After a failure no app has a rule yet,
/// so every app stays in the sheet.
enum InstalledAppsAllowing {
    /// A signed app (by a developer or by Apple itself) starts ticked; an unsigned or ad hoc one does not.
    static func startsChosen(_ signature: CodeSignatureInfo?) -> Bool { signature?.signer != nil || signature?.platformBinary == true }
    /// Whether a rule in force decides about the app as a whole, by path or by signature, so that an allow rule beside it would be
    /// a second decision, and beside a block a tie. The filter being off does not undo a decision.
    static func isDecided(_ subject: AppSubject, by rules: [Rule], groups: [RuleGroup], now: Date) -> Bool {
        rules.contains { rule in
            var whole = rule
            whole.groupID = nil
            return AppStanding.coversWholeApp(whole) && (rule.userID == nil || rule.userID == getuid()) && subject.isNamed(by: rule.process)
                && RuleActivity.inactiveReasons(of: rule, groups: groups, filterEnabled: true, activeProfileID: nil, at: now).isEmpty
        }
    }
    /// The app's program by its real file, which is how a running one is reported: Safari in Applications is a link to another place.
    static func program(ofAppAt url: URL) -> String? { Bundle(url: url)?.executableURL.map { RuleDraft.programPath($0.path) } }
    static func matches(_ app: InstalledAppsSheet.Candidate, _ search: String) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || app.name.localizedCaseInsensitiveContains(q)
    }
    /// Space ticks the picked row, only while the search shows it: a tick nobody sees would be allowed with the rest.
    static func toggle(_ id: String?, in apps: inout [InstalledAppsSheet.Candidate], search: String) -> Bool {
        guard let i = apps.firstIndex(where: { $0.id == id }), matches(apps[i], search) else { return false }
        apps[i].chosen.toggle()
        return true
    }
    /// The rule "Allowed" on the Apps page makes: the app may connect, but nobody may connect to it.
    static func rule(for app: InstalledAppsSheet.Candidate, seen: SeenProgram? = nil, pathOnly: Bool) -> Rule {
        var rule = Rule(id: UUID().uuidString, action: .allow)
        let subject = AppSubject(path: app.executable, signature: app.signature).recognised(as: seen)
        rule.process = seen == nil ? subject.claimedPattern(pathOnly: pathOnly) : subject.pattern(pathOnly: pathOnly)
        rule.direction = .outgoing
        rule.notes = tr("Allowed as an app installed before OpenConnection.")
        return rule
    }
    static func run(
        _ apps: [InstalledAppsSheet.Candidate], add: ([InstalledAppsSheet.Candidate]) throws -> Void
    ) -> (remaining: [InstalledAppsSheet.Candidate], error: Error?) {
        let chosen = apps.filter(\.chosen)
        do { try add(chosen) } catch { return (apps, error) }
        return (apps.filter { !$0.chosen }, nil)
    }
}
