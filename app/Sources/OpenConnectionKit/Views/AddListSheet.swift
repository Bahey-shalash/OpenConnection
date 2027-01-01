import SwiftUI
import UniformTypeIdentifiers
import PolicyCore
import PolicyWire

/// The one sheet that adds a list, from the Blocking page and from Online Lists: the lists that are offered, a web address or a file.
struct NewBlocklistSheet: View {
    @Environment(ListDownloader.self) private var lists
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @Environment(\.dismiss) private var dismiss
    /// The field on top: words to look for, or a web address.
    @State private var search: String
    @State private var url = ""
    @State private var name: String
    @State private var kind: SubscriptionKindWire = .blocklist
    @State private var interval: SubscriptionInterval = .weekly
    @State private var disableAllow = true
    @State private var error: String?
    /// The list from an address that is being added. Cancel stops it.
    @State private var adding: Task<Void, Never>?
    @State private var commands = SubscriptionCommands()
    @State private var choosingFile = false
    /// The offers that were there already when the sheet opened. They come last, and a list that is added now stays where it is.
    @State private var had: Set<String> = []
    @FocusState private var focus: Field?
    var onCreated: (RuleGroup) -> Void

    private enum Field { case search, name }

    /// `name` and `url` prefill the form, for an address that was dropped or opened from a link.
    init(name: String = "", url: String = "", onCreated: @escaping (RuleGroup) -> Void) {
        self.onCreated = onCreated
        _name = State(initialValue: name)
        _search = State(initialValue: url)
    }

    private var adder: ListAdder { ListAdder(mirror: mirror, repository: repository, history: history, lists: lists) }
    private var locked: Bool { settingsStore.editingLocked }
    private var searched: String? { ListAddress.typed(search) }
    private var address: String { searched ?? url.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        SheetPage(
            "Add a List", help: .blocklist, text: "A list can block sites for every app. A list from the web is renewed for you.",
            problem: invalid ?? nameTaken ?? error,
            width: 520
        ) {
            TextField("Search", text: $search, prompt: Text("Search lists or paste a web address")).labelsHidden().textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search lists or paste a web address").focused($focus, equals: .search)
            if searched == nil {
                offers
                webAddress
            } else {
                CardSection { details }
            }
            if !mirror.isRemote { Note("If the list cannot be downloaded now, it starts empty and you can fill it from a file.") }
        } buttons: {
            Button("From a File…") { choosingFile = true }.disabled(locked || adding != nil)
            if adding != nil { ProgressView().controlSize(.small) }
            Spacer()
            Button(address.isEmpty ? tr("Done") : tr("Cancel")) {
                adding?.cancel()
                dismiss()
            }.keyboardShortcut(.cancelAction)
            if !address.isEmpty {
                Button(adding != nil ? tr("Adding…") : tr("Add Online List"), action: addAddress).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(locked || adding != nil || invalid != nil || nameTaken != nil || !isComplete)
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.plainText, .text, .data], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .onAppear {
            focus = searched == nil ? .search : .name
            had = Set(ListOffers.builtIn(matching: "").filter { repository.builtInGroup($0.id) != nil }.map(\.id))
                .union(SuggestedSubscription.Purpose.allCases.flatMap { ListOffers.suggestions(for: $0, matching: "") }.filter(repository.has).map(\.url))
        }
        .onChange(of: search + url + name) { error = nil }
    }

    // MARK: the lists that are offered

    private var offers: some View {
        let builtIn = newFirst(ListOffers.builtIn(matching: search), key: \.id)
        let web = SuggestedSubscription.Purpose.allCases.map { ($0, newFirst(ListOffers.suggestions(for: $0, matching: search), key: \.url)) }.filter {
            !$0.1.isEmpty
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !builtIn.isEmpty { heading(tr("Comes with OpenConnection")) }
                ForEach(builtIn) { item in
                    offer(tr(item.name), tr(item.summary), added: repository.builtInGroup(item.id) != nil, key: item.id) { install(item) }
                }
                ForEach(web, id: \.0) { purpose, items in
                    heading(purpose.title)
                    ForEach(items) { item in
                        offer(item.name, tr(item.summary), added: repository.has(item), key: item.url) { add(item) }
                    }
                }
                if builtIn.isEmpty, web.isEmpty { Text("No list matches.").font(.callout).foregroundStyle(.secondary) }
            }
            .padding(.trailing, Theme.Spacing.pt10).frame(maxWidth: .infinity, alignment: .leading)
        }
        .alive().frame(height: 240)
    }
    private func newFirst<Offer>(_ offers: [Offer], key: (Offer) -> String) -> [Offer] {
        offers.filter { !had.contains(key($0)) } + offers.filter { had.contains(key($0)) }
    }
    private func heading(_ text: String) -> some View {
        Text(verbatim: text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
    private func offer(_ title: String, _ summary: String, added: Bool, key: String, add: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.callout.weight(.semibold))
                    Text(verbatim: summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if commands.isBusy(key) { ProgressView().controlSize(.small) }
                // The button turns into what it did, where it was.
                Button(action: add) { MorphingText(added ? tr("Added") : tr("Add")) }.controlSize(.small)
                    .disabled(added || locked || commands.isBusy(key)).named(added ? tr("Added") : tr("Add"), for: title)
            }
            if !added, let outcome = commands.results[key] { ProblemText(outcome.text) }
        }
    }
    private func install(_ item: BuiltInBlocklist) {
        do {
            _ = try history.perform(tr("Add List")) { try repository.installBuiltIn(item) }
        } catch { self.error = errorText(error) }
    }
    private func add(_ item: SuggestedSubscription) {
        Task { await commands.run(item.url) { try await adder.add(url: item.url, name: adder.freeName(item.name)) } }
    }

    // MARK: an address or a file

    private var webAddress: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(tr("From a Web Address"))
            CardSection {
                RowField("Web address", prompt: "https://example.com/list.txt", text: $url)
                if !address.isEmpty { details }
            }
        }
        .motion(.standard, value: address.isEmpty)
    }
    @ViewBuilder private var details: some View {
        RowField("Name", prompt: ListAddress.name(for: address), text: $name).focused($focus, equals: .name)
        // Without the service the list is fetched once, so there is no schedule or kind to pick.
        if mirror.isRemote {
            ValueRow("Update") {
                Picker("Update", selection: $interval) { ForEach(SubscriptionInterval.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            }
            ValueRow("Kind") {
                Picker("Kind", selection: $kind.moving(.standard)) {
                    Text("Blocklist").tag(SubscriptionKindWire.blocklist)
                    Text("Rule group").tag(SubscriptionKindWire.ruleGroup)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if kind == .ruleGroup { RowSwitch("Let me review new allow rules first", isOn: $disableAllow) }
        }
    }
    /// Said of a typed name only, and not of the list's own while it is being added.
    private var nameTaken: String? {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard adding == nil, !typed.isEmpty, adder.freeName(typed) != typed else { return nil }
        return tr("A group named %@ already exists.", typed)
    }
    private var isComplete: Bool { !(name.trimmingCharacters(in: .whitespaces).isEmpty && ListAddress.name(for: address).isEmpty) }
    /// Said while the person types. An address that is only begun is not wrong yet.
    private var invalid: String? {
        guard !address.isEmpty, !"https://".hasPrefix(address.lowercased()) else { return nil }
        return (try? BlocklistParser.validateSubscriptionURL(address)) == nil ? tr("The address must use HTTPS and carry no credentials or fragment.") : nil
    }
    private func addAddress() {
        let typed = name.trimmingCharacters(in: .whitespaces)
        let (target, title) = (address, typed.isEmpty ? adder.freeName(ListAddress.name(for: address)) : typed)
        adding = Task {
            defer { adding = nil }
            do {
                let group = try await adder.add(url: target, name: title, kind: kind, interval: interval, disableNewAllowRules: disableAllow)
                if let group { onCreated(group) }
                dismiss()
            } catch is CancellationError {
            } catch { self.error = errorText(error) }
        }
    }
    private func importFiles(_ urls: [URL]) {
        var failures: [String] = []
        for file in urls {
            do {
                let result = try repository.importListFile(file, history: history)
                history.say(result.notice, offersUndo: true)
                if let group = repository.groups.first(where: { $0.id == result.groupID }) { onCreated(group) }
            } catch { failures.append(tr("Could not import %@: %@", file.lastPathComponent, errorText(error))) }
        }
        if failures.isEmpty { dismiss() } else { error = failures.joined(separator: "\n") }
    }
}
