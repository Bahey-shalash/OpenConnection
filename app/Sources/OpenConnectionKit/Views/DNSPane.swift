import SwiftUI
import PolicyCore
import PolicyWire

struct DNSPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(QuickControls.self) private var controls
    @Environment(DNSTestRunner.self) private var dnsTest
    @Environment(DNSSettingsFollower.self) private var dnsSettings
    @Environment(RuleRepository.self) private var repository
    @Environment(ConfigurationMirror.self) private var mirror
    @Environment(DNSDashboardModel.self) private var lookups
    @Environment(Navigator.self) private var navigator
    @Environment(ChangeHistory.self) private var history
    @State private var showExceptionSheet = false
    var body: some View {
        @Bindable var store = settingsStore
        let dns = store.settings.dns
        let encrypting = dns.isEncrypting(activeProfileID: repository.activeProfileID)
        PaneScaffold(.dns) {
            VStack(alignment: .leading, spacing: 22) {
                if !activation.shownState(.dnsProxy, protection: controls.protection).isActive {
                    BannerWithLink(text: "The DNS proxy is not running. What you set here is kept until it runs.", button: "Open System…") {
                        navigator.open(.status())
                    }
                }
                // Why a change made here does not arrive.
                if let message = mirror.syncMessage { Banner(text: message).spoken(tr(message)) }
                lookupsSection(encrypting: encrypting)
                // Without encryption every lookup goes where macOS sends it, so there is nothing to choose.
                if dns.enabled { encryptionSections.transition(.card) }
            }
        }
        .motion(.standard, value: dns.enabled)
        .motion(.quick, value: dnsTest.isRunning)
        .sheet(isPresented: $showExceptionSheet) { DNSExceptionSheet() }
        .task { await activation.refreshFromSystem() }
    }
    private func lookupsSection(encrypting: Bool) -> some View {
        @Bindable var store = settingsStore
        let dns = store.settings.dns
        return CardSection("Lookups", help: .encryptedLookups) {
            CheckBlock(
                "Encrypt lookups",
                detail: SettingsText.dnsEncryptionDetail(
                    dns, activeProfileID: repository.activeProfileID, status: dnsSettings.status(isBackup: false, encrypting: encrypting)),
                isOn: $store.settings.dns.enabled.moving(.standard))
            if !dns.enabled { Note("Turn it on to choose a DNS server, exceptions and what each profile does.").transition(.card) }
            CheckBlock(
                SettingsText.blockInDNS,
                detail: "No app can look up the sites you block, so they never load. Sites you allowed keep working. This needs the DNS proxy.",
                isOn: $store.settings.dns.dnsBlocking)
            VStack(alignment: .leading, spacing: 6) {
                Note("The DNS page shows what your apps look up and what was blocked.")
                HStack {
                    Button("Dashboard") { showDNSPage(tab: 0) }
                    Button("Log") { showDNSPage(tab: 1) }
                }
            }
        }
    }
    private func showDNSPage(tab: Int) { navigator.open(.dns, narrowing: { [lookups] in lookups.tab = tab }) }
    private func status(isBackup: Bool, profile: String? = nil) -> ResolverStatus? {
        dnsSettings.status(isBackup: isBackup, profile: profile, in: settingsStore.settings.dns, activeProfileID: repository.activeProfileID)
    }
    @ViewBuilder private var encryptionSections: some View {
        @Bindable var store = settingsStore
        let dns = store.settings.dns
        CardSection("DNS Server") {
            ResolverEditor(choice: $store.settings.dns.primary, number: 1, status: status(isBackup: false))
        }
        CardSection("Backup DNS Server") {
            Toggle(
                "Use a backup server",
                isOn: Binding(
                    get: { store.settings.dns.secondary != nil },
                    set: { store.useBackupServer($0) }
                ).moving(.standard)
            ).toggleStyle(.checkbox)
            if store.settings.dns.secondary != nil {
                VStack(alignment: .leading, spacing: 8) {
                    ResolverEditor(
                        choice: Binding(get: { store.settings.dns.secondary ?? DNSResolverChoice() }, set: { store.settings.dns.secondary = $0 }),
                        number: 2, status: status(isBackup: true))
                    Note("Used when the first server fails or takes longer than 200 ms.")
                }
            }
        }
        exceptions(store)
        if !repository.profiles.isEmpty {
            CardSection("Profiles") {
                ForEach(repository.shownProfiles, id: \.id) { p in profileRow(p, store: store) }
                Note("While a profile is on, it can turn encryption off or use its own DNS server. Its own exceptions apply as well.")
            }
        }
        let problems = dns.problems(profileNames: Dictionary(repository.profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }))
        if !problems.isEmpty {
            CardSection("Needs attention") { ForEach(problems, id: \.self) { Text($0).font(.callout).foregroundStyle(Theme.deny) } }
        }
        if dnsTest.canRun { testSection }
    }
    private var testSection: some View {
        @Bindable var store = settingsStore
        return CardSection("Test") {
            HStack {
                Button("Run Test") { Task { await dnsTest.run() } }.disabled(dnsTest.isRunning || testDomainProblem != nil)
                if dnsTest.isRunning { ProgressView().controlSize(.small).transition(.opacity) }
                Picker("Domain", selection: $store.settings.dns.testDomainIsCustom.moving(.standard)) {
                    Text("Random domain").tag(false)
                    Text("Custom domain").tag(true)
                }.labelsHidden().fixedSize()
            }
            if store.settings.dns.testDomainIsCustom {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Domain to look up", text: $store.settings.dns.testDomain).accessibilityLabel("Domain to look up").textFieldStyle(
                        .roundedBorder
                    )
                    .onSubmit { if testDomainProblem == nil { Task { await dnsTest.run() } } }
                    if let testDomainProblem { Text(verbatim: testDomainProblem).font(.caption).foregroundStyle(Theme.deny) }
                }
            }
            if dnsTest.isRunning {
                Note("Looking the name up…").spoken(tr("Looking the name up…"))
            } else if let r = dnsTest.result {
                Text(verbatim: "\(r.domain): \(r.message)").font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .spoken("\(r.domain): \(r.message)")
            } else {
                Note("Looks up a domain with the servers above and shows the result.")
            }
        }
    }
    private func exceptions(_ store: SettingsStore) -> some View {
        CardSection("Exceptions") {
            if store.settings.dns.exceptions.isEmpty { Note("No exceptions.") }
            ForEach(store.settings.dns.exceptions) { e in
                HStack(spacing: 8) {
                    Text(verbatim: e.domain).lineLimit(1).truncationMode(.middle).help(Text(verbatim: e.domain))
                    Spacer()
                    Text(verbatim: e.plainServer.isEmpty ? tr("System DNS") : e.plainServer).foregroundStyle(.secondary).lineLimit(1)
                        .help(Text(verbatim: e.plainServer))
                    PillBadge(
                        text: SettingsText.exceptionScope(
                            profileID: e.profileID, profileName: e.profileID.flatMap { id in repository.profiles.first { $0.id == id }?.name }))
                    Button {
                        history.remove(
                            e, from: \.dns.exceptions, in: store, name: tr("Remove Exception"), saying: tr("Exception for %@ removed", e.domain))
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(e.domain)")).help("Remove")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("Add an Exception…") { showExceptionSheet = true }
                Note(
                    """
                    These domains, with everything under them, are looked up without encryption, for example names inside a company \
                    network.
                    """
                )
                Note("Names that a VPN or a configuration profile assigns to its own DNS servers go to those servers, without encryption as well.")
            }
        }
    }
    private var testDomainProblem: String? {
        let dns = settingsStore.settings.dns
        return dns.testDomainIsCustom ? DNSTestRunner.domainProblem(dns.testDomain) : nil
    }
    @ViewBuilder private func profileRow(_ p: Profile, store: SettingsStore) -> some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: p.name).lineLimit(1).help(Text(verbatim: p.name))
                Spacer()
                Picker(
                    p.name,
                    selection: Binding(
                        get: { store.settings.dns.mode(forProfile: p.id) }, set: { store.setDNSMode($0, forProfile: p.id) }
                    ).moving(.standard)
                ) {
                    Text("Same as other profiles").tag(DNSProfileMode.base)
                    Text("Encrypted DNS off").tag(DNSProfileMode.encryptionOff)
                    Text("Own DNS server").tag(DNSProfileMode.ownResolver)
                }.labelsHidden().fixedSize()
            }
            if store.settings.dns.mode(forProfile: p.id) == .ownResolver {
                ResolverEditor(
                    choice: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.primary ?? DNSResolverChoice() },
                        set: { store.settings.dns.profileResolvers[p.id]?.primary = $0 }), number: 1, status: status(isBackup: false, profile: p.id),
                    profile: p.id)
                Toggle(
                    "Backup server for \(p.name)",
                    isOn: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.secondary != nil },
                        set: { store.useBackupServer($0, profile: p.id) }
                    ).moving(.standard)
                ).toggleStyle(.checkbox)
                if store.settings.dns.profileResolvers[p.id]?.secondary != nil {
                    ResolverEditor(
                        choice: Binding(
                            get: { store.settings.dns.profileResolvers[p.id]?.secondary ?? DNSResolverChoice() },
                            set: { store.settings.dns.profileResolvers[p.id]?.secondary = $0 }), number: 2, status: status(isBackup: true, profile: p.id),
                        profile: p.id)
                }
            }
        }
    }
}

/// One resolver: [number] [provider popup] [protocol popup] [status], and the extra fields of a custom resolver below.
private struct ResolverEditor: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Binding var choice: DNSResolverChoice
    var number: Int
    var status: ResolverStatus?
    /// The profile whose own server this is.
    var profile: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "\(number).circle").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                Picker(
                    selection: Binding(
                        get: { choice.preset ?? "custom" },
                        set: { v in
                            var next = choice
                            settingsStore.choose(server: v == "custom" ? nil : v, for: &next, at: "\(profile ?? "")/\(number)")
                            choice = next
                        }
                    ).moving(.standard)
                ) {
                    ForEach(DNSPresets.all, id: \.name) { Text(verbatim: tr("%@ (%@)", $0.name, tr($0.jurisdiction))).tag($0.name) }
                    Text("Custom…").tag("custom")
                } label: {
                    Text(verbatim: "\(tr("DNS Server")), \(number)")
                }.labelsHidden().fixedSize()
                Picker(selection: $choice.dnsProtocol.moving(.standard)) {
                    let allowed = choice.preset.flatMap { n in DNSPresets.all.first { $0.name == n }?.protocols } ?? DNSProtocolChoice.allCases
                    ForEach(allowed) { Text($0.short).tag($0).help($0.title) }
                } label: {
                    Text(verbatim: "\(tr("Protocol")), \(number)")
                }.labelsHidden().fixedSize()
                if let status { ResolverDot(status: status, isEncrypted: choice.dnsProtocol.isEncrypted) }
                Spacer(minLength: 0)
            }
            if choice.preset == nil {
                VStack(alignment: .leading, spacing: 8) {
                    field("Server host or name") { TextField("", text: $choice.host) }
                    field("IP address to reach it by (optional, for servers given by name)") {
                        TextField("", text: Binding(get: { choice.bootstrapAddress ?? "" }, set: { choice.bootstrapAddress = $0.isEmpty ? nil : $0 }))
                    }
                    if choice.hasPortField {
                        field("Server port") {
                            TextField("", value: $choice.typedPort, format: .number.grouping(.never), prompt: Text("Default \(choice.dnsProtocol.defaultPort)"))
                        }
                    }
                    if choice.dnsProtocol == .https { field("Server URL") { TextField("", text: $choice.url) } }
                    if choice.dnsProtocol.isEncrypted { field("Server SPKI pin (base64 SHA-256, optional)") { TextField("", text: $choice.spkiBase64) } }
                }.textFieldStyle(.roundedBorder).frame(maxWidth: 460).padding(.leading, Theme.Spacing.pt30)
            }
            ResolverNotes(choice: choice, status: status).padding(.leading, Theme.Spacing.pt30)
        }
    }
    /// The name stands above its field: inside the field it was gone once something was typed.
    private func field(_ name: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            content().accessibilityLabel(Text(name))
        }
    }
}

/// Whether a server is in use. Green stays for lookups that are encrypted.
private struct ResolverDot: View {
    let status: ResolverStatus
    let isEncrypted: Bool
    var body: some View {
        if isEncrypted {
            StatusDot(text: status.text, tint: status.isLive ? Theme.allow : .secondary)
        } else {
            StatusDot(text: tr("Not encrypted"), tint: Theme.ask)
        }
    }
}

/// What is wrong with a server, and where its lookups are not encrypted although the page is about encryption.
private struct ResolverNotes: View {
    let choice: DNSResolverChoice
    let status: ResolverStatus?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(choice.validate(), id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.deny) }
            if !choice.dnsProtocol.isEncrypted {
                Text("This protocol does not encrypt lookups. Choose HTTPS, TLS or QUIC.").font(.caption).foregroundStyle(Theme.ask)
            } else if choice.isFoundByName {
                Note("Without an IP address, the name of this server itself is looked up without encryption.")
            }
            if status == .notApplied { Note("Not in use yet. The DNS proxy still runs with other settings.") }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A site that is looked up without encryption.
struct DNSExceptionSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var server = ""
    @State private var profileID: String?
    @State private var error: String?
    @FocusState private var siteFocused: Bool
    /// What is wrong with what is typed, said while typing.
    private var typingProblem: String? {
        guard !domain.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return settingsStore.settings.dns.exceptionProblem(domain: domain, plainServer: server, profileID: profileID)
    }
    var body: some View {
        SheetPage(
            "Look Up a Site Without Encryption", text: "For names that only a server in your network knows, for example inside a company.",
            problem: typingProblem ?? error
        ) {
            CardSection {
                RowField("Site", prompt: "intranet.example.com", text: $domain).focused($siteFocused)
                RowField("DNS server", prompt: "Empty for the one macOS uses", text: $server)
                ValueRow("Counts") {
                    Picker("Counts", selection: $profileID) {
                        Text("In every profile").tag(String?.none)
                        ForEach(repository.shownProfiles, id: \.id) { Text("Only in \($0.name)").tag(String?.some($0.id)) }
                    }.fitsItsRow().labelsHidden()
                }
            }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add") {
                do {
                    try settingsStore.settings.dns.addException(domain: domain, plainServer: server, profileID: profileID)
                    dismiss()
                } catch { self.error = errorText(error) }
            }
            .keyboardShortcut(.defaultAction).disabled(domain.trimmingCharacters(in: .whitespaces).isEmpty || typingProblem != nil)
        }
        .onAppear { siteFocused = true }
    }
}
