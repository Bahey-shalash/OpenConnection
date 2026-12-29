import SwiftUI
import PolicyCore
import PolicyWire

struct DNSPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ActivationModel.self) private var activation
    @Environment(DNSTestRunner.self) private var dnsTest
    @Environment(RuleRepository.self) private var repository
    @Environment(\.openWindow) private var openWindow
    @State private var showExceptionSheet = false
    var body: some View {
        @Bindable var store = settingsStore
        let dns = store.settings.dns
        let encrypting = dns.isEncrypting(activeProfileID: repository.activeProfileID)
        PaneScaffold(.dns) {
            VStack(alignment: .leading, spacing: 22) {
                grid {
                    SettingsRow(
                        label: "DNS Encryption",
                        detail: SettingsText.dnsEncryptionDetail(enabled: dns.enabled, encrypting: encrypting)
                    ) {
                        OnOffSwitch(title: "DNS Encryption", isOn: $store.settings.dns.enabled)
                    }
                    if !activation.state(.dnsProxy).isActive {
                        IndentRow {
                            Note("The DNS proxy is not running. Turn it on under Install and Activate; these settings are saved and apply once it runs.")
                        }
                    }
                    IndentRow {
                        HStack {
                            Button("Open Dashboard…") { openWindow(.dnsDashboard) }
                            Button("Open Log…") { openWindow(.dnsLog) }
                        }
                    }
                    SettingsRow(
                        label: "DNS Blocking",
                        detail:
                            "Like Pi-hole, on this Mac: names on active blocklists and domain block rules get 0.0.0.0 instead of an address, for "
                            + "every program. A domain allow rule keeps a name resolving. Needs the DNS proxy."
                    ) {
                        OnOffSwitch(title: "DNS Blocking", isOn: $store.settings.dns.dnsBlocking)
                    }
                }
                CardSection("Primary Resolver") {
                    ResolverEditor(choice: $store.settings.dns.primary, number: 1, status: .primary(encrypting: encrypting))
                }
                CardSection("Secondary Resolver") {
                    Toggle(
                        "Use a secondary resolver",
                        isOn: Binding(
                            get: { store.settings.dns.secondary != nil },
                            set: { store.settings.dns.secondary = $0 ? DNSResolverChoice.secondaryDefault : nil })
                    ).toggleStyle(.checkbox)
                    if store.settings.dns.secondary != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            ResolverEditor(
                                choice: Binding(get: { store.settings.dns.secondary ?? DNSResolverChoice() }, set: { store.settings.dns.secondary = $0 }),
                                number: 2, status: .secondary(encrypting: encrypting))
                            Note("Used when the primary fails or takes longer than 200 ms.")
                        }
                    }
                }
                CardSection("Exceptions") {
                    if store.settings.dns.exceptions.isEmpty { Note("No exceptions.") }
                    ForEach(store.settings.dns.exceptions) { e in
                        HStack(spacing: 8) {
                            Text(verbatim: e.domain).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(verbatim: e.plainServer.isEmpty ? tr("System DNS") : e.plainServer).foregroundStyle(.secondary).lineLimit(1)
                            PillBadge(
                                text: SettingsText.exceptionScope(
                                    profileID: e.profileID, profileName: e.profileID.flatMap { id in repository.profiles.first { $0.id == id }?.name }))
                            Button {
                                store.settings.dns.exceptions.removeAll { $0.id == e.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless).accessibilityLabel(Text("Remove \(e.domain)"))
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Add Exception for Domain…") { showExceptionSheet = true }
                        Note(
                            "A domain and all its subdomains skip encrypted DNS. A blank server uses the system resolver. An exception never falls "
                                + "back to the encrypted resolver."
                        )
                    }
                }
                if !repository.profiles.isEmpty {
                    CardSection("Profiles") {
                        ForEach(repository.profiles, id: \.id) { p in profileRow(p, store: store) }
                        Note("While a profile is active it can turn encrypted DNS off or use its own resolvers. Its own exceptions apply as well.")
                    }
                }
                let problems = dns.problems(knownProfileIDs: Set(repository.profiles.map(\.id)))
                if !problems.isEmpty { CardSection("Needs attention") { ForEach(problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.red) } } }
                if dnsTest.canRun {
                    CardSection("Test") {
                        HStack {
                            Button("Run Test") { Task { await dnsTest.run() } }
                            Picker("Domain", selection: $store.settings.dns.testDomainIsCustom) {
                                Text("Random domain").tag(false)
                                Text("Custom domain").tag(true)
                            }.labelsHidden().fixedSize()
                        }
                        if store.settings.dns.testDomainIsCustom {
                            TextField("Domain to look up", text: $store.settings.dns.testDomain).textFieldStyle(.roundedBorder)
                        }
                        if let r = dnsTest.result {
                            Note("\(r.domain): \(r.message)")
                        } else {
                            Note("Looks up a domain with the configured resolvers and reports the result.")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showExceptionSheet) { ExceptionSheet() }
    }
    @ViewBuilder private func profileRow(_ p: Profile, store: SettingsStore) -> some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: p.name)
                Spacer()
                Picker(
                    p.name, selection: Binding(get: { store.settings.dns.mode(forProfile: p.id) }, set: { store.settings.dns.setMode($0, forProfile: p.id) })
                ) {
                    Text("Same as other profiles").tag(DNSProfileMode.base)
                    Text("Encrypted DNS off").tag(DNSProfileMode.encryptionOff)
                    Text("Own resolver").tag(DNSProfileMode.ownResolver)
                }.labelsHidden().fixedSize()
            }
            if store.settings.dns.mode(forProfile: p.id) == .ownResolver {
                ResolverEditor(
                    choice: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.primary ?? DNSResolverChoice() },
                        set: { store.settings.dns.profileResolvers[p.id]?.primary = $0 }), number: 1, status: nil)
                Toggle(
                    "Secondary resolver for \(p.name)",
                    isOn: Binding(
                        get: { store.settings.dns.profileResolvers[p.id]?.secondary != nil },
                        set: { store.settings.dns.profileResolvers[p.id]?.secondary = $0 ? DNSResolverChoice.secondaryDefault : nil })
                ).toggleStyle(.checkbox)
                if store.settings.dns.profileResolvers[p.id]?.secondary != nil {
                    ResolverEditor(
                        choice: Binding(
                            get: { store.settings.dns.profileResolvers[p.id]?.secondary ?? DNSResolverChoice() },
                            set: { store.settings.dns.profileResolvers[p.id]?.secondary = $0 }), number: 2, status: nil)
                }
            }
        }
    }
}

/// One resolver: [number] [provider popup] [protocol popup] [status], and the extra fields of a custom resolver below.
private struct ResolverEditor: View {
    @Binding var choice: DNSResolverChoice
    var number: Int
    var status: ResolverStatus?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "\(number).circle").font(.title3).foregroundStyle(.secondary).accessibilityHidden(true)
                Picker(
                    "Resolver",
                    selection: Binding(
                        get: { choice.preset ?? "custom" },
                        set: { v in
                            if v == "custom" {
                                choice.preset = nil
                            } else if let p = DNSPresets.all.first(where: { $0.name == v }) {
                                choice.preset = v
                                if !p.protocols.contains(choice.dnsProtocol) { choice.dnsProtocol = p.protocols[0] }
                            }
                        })
                ) {
                    ForEach(DNSPresets.all, id: \.name) { Text(verbatim: tr("%@ (%@)", $0.name, tr($0.jurisdiction))).tag($0.name) }
                    Text("Custom…").tag("custom")
                }.labelsHidden().frame(minWidth: 200, maxWidth: 260)
                Picker("Protocol", selection: $choice.dnsProtocol) {
                    let allowed = choice.preset.flatMap { n in DNSPresets.all.first { $0.name == n }?.protocols } ?? DNSProtocolChoice.allCases
                    ForEach(allowed) { Text($0.short).tag($0).help($0.title) }
                }.labelsHidden().frame(width: 110)
                if let status { StatusDot(text: status.text, tint: status.isLive ? .green : .secondary) }
                Spacer(minLength: 0)
            }
            if choice.preset == nil {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Server host or name", text: $choice.host)
                    TextField(
                        "Bootstrap IP address (optional, for resolvers given by name)",
                        text: Binding(get: { choice.bootstrapAddress ?? "" }, set: { choice.bootstrapAddress = $0.isEmpty ? nil : $0 }))
                    TextField("Server port", value: $choice.port, format: .number.grouping(.never), prompt: Text("Default \(choice.dnsProtocol.defaultPort)"))
                    if choice.dnsProtocol == .https { TextField("Server URL", text: $choice.url) }
                    if choice.dnsProtocol.isEncrypted { TextField("Server SPKI pin (base64 SHA-256, optional)", text: $choice.spkiBase64) }
                }.textFieldStyle(.roundedBorder).frame(maxWidth: 460).padding(.leading, Theme.Spacing.pt30)
            }
            ForEach(choice.validate(), id: \.self) { Text($0).font(.caption).foregroundStyle(.red).padding(.leading, Theme.Spacing.pt30) }
        }
    }
}
private struct ExceptionSheet: View {
    @Environment(RuleRepository.self) private var repository
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var domain = ""
    @State private var server = ""
    @State private var profileID: String?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Add Exception for Domain…", systemImage: "lock.open").font(.headline)
            TextField("Domain", text: $domain).textFieldStyle(.roundedBorder)
            TextField("Unencrypted DNS server IP (empty for system DNS)", text: $server).textFieldStyle(.roundedBorder)
            Picker("Effective", selection: $profileID) {
                Text("In all profiles").tag(String?.none)
                ForEach(repository.profiles, id: \.id) { Text("Only in \($0.name)").tag(String?.some($0.id)) }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    do {
                        try settingsStore.settings.dns.addException(domain: domain, plainServer: server, profileID: profileID)
                        dismiss()
                    } catch { self.error = String(describing: error) }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 440).padding(Theme.Spacing.pt20)
    }
}
