import SwiftUI
import PolicyCore
import PolicyWire

private enum InfoTab: String, CaseIterable, Identifiable {
    case details = "Details", origin = "Origin", notes = "Notes", warnings = "Warnings"
    var id: String { rawValue }
}

/// Icon of the connecting program: the enclosing application bundle's icon when there is one, a generic symbol otherwise.
private struct ProcessIcon: View {
    let path: String
    let incoming: Bool
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: incoming ? "arrow.down.app.fill" : "app.dashed").resizable().scaledToFit().padding(6).foregroundStyle(.secondary)
            }
        }
        .frame(width: 48, height: 48)
        .onAppear {
            // Walk up to the .app bundle so a helper inside an application shows the application's icon.
            var url = URL(fileURLWithPath: path)
            var found: URL?
            while url.path != "/" {
                if url.pathExtension == "app" { found = url }
                url.deleteLastPathComponent()
            }
            if let found { image = NSWorkspace.shared.icon(forFile: found.path) }
        }
        .accessibilityHidden(true)
    }
}

/// The connection alert. Shown in its own window and in the Connection Alerts section. Anatomy follows spec section 4.1:
/// header with the summary sentence, Details / Notes / Warnings, lifetime and profile controls, scope choices, Deny and Allow,
/// and the automatic-confirmation countdown strip.
struct AlertCardView: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(Navigator.self) private var navigator
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    let request: AlertRequest
    @State private var showDetails = false
    @State private var tab: InfoTab = .details
    @State private var notes = ""
    @State private var confirmCancelAll = false
    @State private var confirmDisableIdentity = false
    @FocusState private var noteFieldFocused: Bool
    private var terminated: Bool { alerts.cancellation.isTerminated(request) }
    private var siblings: Int { alerts.cancellation.siblings(of: request).count }
    private var warnings: [String] {
        var w: [String] = []
        if request.evidenceUnresolved {
            w.append("Rules disagree or evidence is incomplete for this connection, so the policy asks you. " + (request.limitations.first ?? ""))
        }
        if request.verifiedHostnames.isEmpty, let asserted = request.assertedHostname {
            w.append("The application claims the name \(asserted), but no DNS lookup confirms it. The address is shown instead.")
        }
        if request.askRuleID != nil { w.append("This alert is shown because an Ask rule matches the connection.") }
        if let h = request.bestName, h.hasPrefix("xn--") || h.contains(".xn--") { w.append("\(h) is an internationalized name. Check the spelling carefully.") }
        return w
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            infoSection
            if alerts.identity.identityPanelVisible(request), let issue = request.signatureIssue { identityPanel(issue) } else { replyPanel }
            countdown
            Text(verbatim: alerts.status).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.tail)
        }
        .padding(18)
        .onAppear { notes = "" }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: String(localized: "Connection alert: \(request.processName)")))
        .confirmationDialog("Cancel all \(siblings + 1) attempts?", isPresented: $confirmCancelAll, titleVisibility: .visible) {
            Button("Cancel All", role: .destructive) { Task { await alerts.cancel(all: true) } }
            Button("Review Others") { Task { await alerts.cancel(all: false) } }
            Button("Keep Waiting", role: .cancel) {}
        } message: {
            Text(
                """
                \(siblings) more questions from \(request.processName), which has quit. Drop them all, or look at each?
                """
            )
        }
        .confirmationDialog("Turn off identity checks for \(request.processName)?", isPresented: $confirmDisableIdentity, titleVisibility: .visible) {
            Button("Turn Off Identity Checks", role: .destructive) {
                if alerts.identity.identityViaService(request) {
                    Task { await alerts.resolveIdentity(.disableIdentityCheck) }
                } else {
                    alerts.disableIdentityCheck()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A replaced or tampered copy of this program would no longer be noticed. Rules made here will match by path only.")
        }
    }
    private var autoWord: String {
        let a = request.signatureIssue != nil ? TimeoutAction.deny : settingsStore.settings.alert.timeoutAction
        return a == .allow ? "allowed" : a == .deny ? "denied" : "cancelled"
    }

    @ViewBuilder private var countdown: some View {
        if let remaining = alerts.countdown.remainingSeconds, let total = alerts.countdown.totalSeconds {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Automatically \(autoWord) in \(remaining) seconds").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel Automatic Confirmation") { alerts.countdown.cancel() }.buttonStyle(.link).font(.caption)
                }
                ProgressView(value: Double(total - remaining), total: Double(max(total, 1))).progressViewStyle(.linear).controlSize(.small)
                    .accessibilityLabel(Text("Automatic confirmation")).accessibilityValue(Text("\(remaining) seconds left"))
            }
        }
    }

    // MARK: header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                ProcessIcon(path: request.processPath, incoming: request.direction == .incoming)
                if terminated {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny).background(Circle().fill(.background)).accessibilityLabel(
                        Text("This process has ended."))
                } else if request.direction == .incoming {
                    Image(systemName: "arrow.down.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Theme.received).background(
                        Circle().fill(.background)
                    ).accessibilityLabel(Text("Incoming"))
                }
            }.frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 3) {
                Menu {
                    Button("Copy Name") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(request.processName, forType: .string)
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: request.processPath)]) }
                    Button("Show in Network Monitor") { navigator.open(.monitor) }
                    Button("Show Rules") {
                        navigator.showRules(for: request.processName)
                    }
                } label: {
                    Text(verbatim: request.processName).font(.title3.bold()).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().help(Text("Actions for this program"))
                Text(verbatim: AlertRuleBuilder.summary(for: request)).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let helper = request.helperPath { Text("via \((helper as NSString).lastPathComponent)").font(.caption).foregroundStyle(.secondary) }
                if terminated { Text("This process has ended.").font(.caption).foregroundStyle(Theme.deny) }
            }
            Spacer(minLength: 0)
            if alerts.queue.queuedBehind > 0 {
                Text("\(alerts.queue.queuedBehind) more…").font(.caption).padding(.horizontal, 8).padding(.vertical, 2).background(.quaternary, in: Capsule())
            }
        }
    }

    // MARK: info tabs

    @ViewBuilder private var infoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Section", selection: $tab) {
                Text("Details").tag(InfoTab.details)
                Text("Origin").tag(InfoTab.origin)
                Text("Notes").tag(InfoTab.notes)
                (warnings.isEmpty ? Text("Warnings") : Text("Warnings (\(warnings.count))")).tag(InfoTab.warnings)
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case .details: details
                case .origin: origin
                case .notes:
                    TextField(
                        "Notes stored with the new rule", text: Binding(get: { alerts.queue.choice.notes }, set: { alerts.queue.choice.notes = $0 }),
                        axis: .vertical
                    )
                    .lineLimit(2...4).textFieldStyle(.roundedBorder).focused($noteFieldFocused)
                case .warnings:
                    if warnings.isEmpty {
                        Label("No warnings for this connection.", systemImage: "checkmark.shield").font(.callout).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) { ForEach(warnings, id: \.self) { Banner(text: $0) } }
                    }
                }
            }.frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        }
        .padding(10).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }
    /// Who is asking, as LuLu shows it: the helper, the chain of parent processes, the signer, and a VirusTotal lookup.
    private var origin: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: request.processName).font(.callout.weight(.semibold))
                if let helper = request.helperPath {
                    Text(verbatim: "via " + (helper as NSString).lastPathComponent).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let chain = request.ancestry, !chain.isEmpty {
                ForEach(Array(chain.enumerated()), id: \.offset) { i, parent in
                    HStack(spacing: 4) {
                        Text(verbatim: String(repeating: "  ", count: i) + "└ ").foregroundStyle(.tertiary)
                        Text(verbatim: parent.path.map { ($0 as NSString).lastPathComponent } ?? tr("unknown")).font(.callout)
                        Text(verbatim: "pid \(parent.pid)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.help(Text(verbatim: parent.path ?? ""))
                }
            } else {
                Text("The parent processes are not known.").font(.caption).foregroundStyle(.secondary)
            }
            CodeSignatureFacts(path: request.helperPath ?? request.processPath)
            Button {
                Task { _ = await CodeSignatureInfo.openVirusTotal(path: request.helperPath ?? request.processPath) }
            } label: {
                Label("Look Up on VirusTotal", systemImage: "safari")
            }
            .buttonStyle(.link).font(.callout).help("Opens VirusTotal's page for this program's SHA-256 in your browser. Nothing is uploaded.")
        }
    }
    private var codeText: String {
        switch (request.processTeam, request.processCodeID) {
        case let (team?, code?): String(localized: "Signed by team \(team), \(code)")
        case let (team?, nil): String(localized: "Signed by team \(team)")
        case let (nil, code?): String(localized: "\(code), no developer team")
        default: String(localized: "No code identity. A path rule will be made.")
        }
    }
    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
            GridRow {
                Text("Address").foregroundStyle(.secondary)
                Text(verbatim: request.isLocalNetwork ? String(localized: "\(request.remoteAddress) (local network)") : request.remoteAddress).textSelection(
                    .enabled)
            }
            GridRow {
                Text("Connection").foregroundStyle(.secondary)
                Text(
                    verbatim: String(
                        localized:
                            """
                            \(request.transport.title) · \(request.direction.title.lowercased()) · port \
                            \(request.remotePort.map(String.init) ?? String(localized: "unknown"))
                            """
                    ))
            }
            GridRow {
                Text("Code").foregroundStyle(.secondary)
                Text(verbatim: codeText).fixedSize(horizontal: false, vertical: true)
            }
            GridRow {
                Text("Path").foregroundStyle(.secondary)
                Text(verbatim: request.processPath).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(Text(verbatim: request.processPath))
            }
            if let a = request.assertedHostname, request.verifiedHostnames.isEmpty {
                GridRow {
                    Text("App claims").foregroundStyle(.secondary)
                    Text(verbatim: String(localized: "\(a) (not confirmed by DNS)")).foregroundStyle(Theme.ask)
                }
            }
            if request.verifiedHostnames.count > 1 {
                GridRow {
                    Text("Other names").foregroundStyle(.secondary)
                    Text(verbatim: request.verifiedHostnames.dropFirst().joined(separator: ", ")).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.callout)
    }

    // MARK: reply

    private var tokens: [AlertToken] {
        let all = AlertRuleBuilder.tokens(for: request)
        let reveal = showDetails || settingsStore.settings.alert.alwaysShowPortDetails
        return Array(all.filter { reveal || !$0.advanced }.prefix(reveal ? 8 : 5))
    }
    private var replyPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Picker("Effective", selection: Binding(get: { alerts.queue.choice.lifetime }, set: { alerts.queue.choice.lifetime = $0 })) {
                    ForEach(Array(AlertRuleBuilder.lifetimeGroups(for: request).enumerated()), id: \.offset) { index, group in
                        if index > 0 { Divider() }
                        ForEach(group) { option in Text(option.appTitle).tag(option) }
                    }
                }.labelsHidden().frame(maxWidth: 190).help(Text("How long the answer lasts"))
                if repository.activeProfileID != nil {
                    Picker(
                        "Profile", selection: Binding(get: { alerts.queue.choice.onlyInActiveProfile }, set: { alerts.queue.choice.onlyInActiveProfile = $0 })
                    ) {
                        Text("Effective in all profiles").tag(false)
                        Text("Effective in “\(controls.activeProfileName)”").tag(true)
                    }.labelsHidden().frame(maxWidth: 240)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 1) {
                ForEach(tokens) { t in
                    let selected = alerts.queue.selectedTokenID == t.id
                    Button {
                        alerts.queue.select(t)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? Color.accentColor : .secondary)
                            Text(verbatim: t.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }.padding(.vertical, 3).padding(.horizontal, 6).contentShape(Rectangle())
                            .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).font(.callout).accessibilityAddTraits(selected ? .isSelected : [])
                }
                HStack {
                    if alerts.queue.choice.lifetime == .once {
                        Text("Once: only this connection is answered. No rule is saved.").font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button(showDetails ? "Fewer Options" : "More Options") { showDetails.toggle() }.buttonStyle(.link).font(.caption).keyboardShortcut(
                        "d", modifiers: []
                    ).disabled(plainKeysBlocked)
                }.padding(.horizontal, 6).padding(.top, 2)
            }
            HStack(spacing: 8) {
                Button {
                    alerts.queue.minimize()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }.help(Text("Minimize to a corner badge (⌘M)")).accessibilityLabel(Text("Minimize")).keyboardShortcut("m", modifiers: .command)
                if terminated {
                    Button("Cancel") { if siblings > 0 { confirmCancelAll = true } else { Task { await alerts.cancel(all: false) } } }.help(
                        Text("The process has ended. Cancel this attempt."))
                } else {
                    Button("Dismiss") { alerts.dismissCurrent() }.help(Text("Leave unanswered. The service applies its own timeout."))
                }
                Spacer()
                Button(role: .destructive) {
                    Task { await alerts.submit(.deny) }
                } label: {
                    Text("Deny").frame(minWidth: 62)
                }.help(Text(settingsStore.settings.alert.confirmWithReturnAndEscape ? "Deny (Esc)" : "Deny (⌥Return)"))
                Button {
                    Task { await alerts.submit(.allow) }
                } label: {
                    Text("Allow").frame(minWidth: 62)
                }.buttonStyle(.borderedProminent).tint(Theme.allow).help(
                    Text(settingsStore.settings.alert.confirmWithReturnAndEscape ? "Allow (Return)" : "Allow (⌘Return)"))
            }.controlSize(.large).disabled(alerts.busy)
            shortcuts
        }
    }
    /// Keys without a modifier are typing while the notes field has focus.
    private var plainKeysBlocked: Bool { !AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: noteFieldFocused) }
    /// Invisible buttons carry the alert's keyboard shortcuts. Answering by key is ignored for the first second.
    private var shortcuts: some View {
        let strict = settingsStore.settings.alert.confirmWithReturnAndEscape
        return HStack(spacing: 0) {
            Button("") { Task { await alerts.keyboardConfirm(.allow) } }.keyboardShortcut(
                strict ? KeyboardShortcut(.return, modifiers: []) : KeyboardShortcut(.return, modifiers: .command)
            ).disabled(strict && plainKeysBlocked)
            Button("") { Task { await alerts.keyboardConfirm(.deny) } }.keyboardShortcut(
                strict ? KeyboardShortcut(.escape, modifiers: []) : KeyboardShortcut(.return, modifiers: .option)
            ).disabled(strict && plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .forever }.keyboardShortcut("f", modifiers: []).disabled(plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .once }.keyboardShortcut("o", modifiers: []).disabled(plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .duration(LifetimeDuration.oneMinute) }.keyboardShortcut("0", modifiers: []).disabled(plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .untilQuit }.keyboardShortcut("q", modifiers: []).disabled(plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .untilLogout }.keyboardShortcut("l", modifiers: []).disabled(plainKeysBlocked)
            Button("") { alerts.queue.choice.lifetime = .untilRestart }.keyboardShortcut("r", modifiers: []).disabled(plainKeysBlocked)
            Button("") { if repository.activeProfileID != nil { alerts.queue.choice.onlyInActiveProfile.toggle() } }.keyboardShortcut("p", modifiers: [])
                .disabled(
                    plainKeysBlocked)
        }.frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    // MARK: signature issue

    @ViewBuilder private func identityPanel(_ issue: SignatureIssue) -> some View {
        if let change = request.identityChange { servicePanel(change, issue: issue) } else { localPanel(issue) }
    }

    /// Old and new identity of each program the service compared, with the three answers it offers.
    private func servicePanel(_ change: IdentityChange, issue: SignatureIssue) -> some View {
        ToolCard(tint: change.severity == .suspicious ? Theme.deny : Theme.ask) {
            Label(issue.headline, systemImage: "exclamationmark.shield.fill").font(.headline).foregroundStyle(
                change.severity == .suspicious ? Theme.deny : Theme.ask)
            ForEach(Array(change.subjects.enumerated()), id: \.offset) { _, subject in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: (subject.role == .helper ? tr("Via") + " " : "") + (subject.path as NSString).lastPathComponent).font(.subheadline.bold())
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 2) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading)
                            Text("Before").foregroundStyle(.secondary)
                            Text("Now").foregroundStyle(.secondary)
                        }
                        GridRow {
                            Text("Signature").foregroundStyle(.secondary)
                            Text(verbatim: IdentityText.kind(subject.stored.signatureKind))
                            Text(verbatim: subject.current.map { IdentityText.kind($0.signatureKind) } ?? "-")
                        }
                        GridRow {
                            Text("Team ID").foregroundStyle(.secondary)
                            Text(verbatim: subject.stored.teamIdentifier ?? "-")
                            Text(verbatim: subject.current?.teamIdentifier ?? "-").foregroundStyle(
                                subject.current?.teamIdentifier == subject.stored.teamIdentifier ? Color.primary : Theme.deny)
                        }
                        GridRow {
                            Text("Identifier").foregroundStyle(.secondary)
                            Text(verbatim: subject.stored.identifier ?? "-").lineLimit(1).truncationMode(.middle)
                            Text(verbatim: subject.current?.identifier ?? "-").lineLimit(1).truncationMode(.middle).foregroundStyle(
                                subject.current?.identifier == subject.stored.identifier ? Color.primary : Theme.deny)
                        }
                        GridRow {
                            Text("CDHash").foregroundStyle(.secondary)
                            Text(verbatim: IdentityText.hash(subject.stored.cdHash)).font(.caption.monospaced())
                            Text(verbatim: IdentityText.hash(subject.current?.cdHash)).font(.caption.monospaced())
                        }
                    }.font(.callout)
                    ForEach(subject.issues, id: \.rawValue) {
                        Text(verbatim: "• " + IdentityText.issue($0)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if !subject.acceptable {
                        Text("This program cannot be accepted: it does not pass a signature check right now.").font(.caption).foregroundStyle(Theme.ask)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Until you decide, nothing you click here allows this connection. The alert denies it by itself after the countdown.").font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel") { alerts.dismissCurrent() }.help(Text("Leave unanswered. The service applies its own timeout."))
                Button("Disable Identity Check…") { confirmDisableIdentity = true }.help(Text("Stop checking this program's signature."))
                Button("Accept Modification") { Task { await alerts.resolveIdentity(.acceptModification) } }.disabled(!change.subjects.allSatisfy(\.acceptable))
                    .help(Text("Remember the signature the program has now."))
                Spacer(minLength: 0)
                Button("Deny Any Connection", role: .destructive) { Task { await alerts.resolveIdentity(.denyAnyConnection) } }.buttonStyle(.borderedProminent)
                    .tint(Theme.deny)
                    .help(Text("Makes an extra-high-priority deny rule for every connection of this program."))
            }.disabled(alerts.busy)
        }
    }

    private func localPanel(_ issue: SignatureIssue) -> some View {
        ToolCard(tint: Theme.deny) {
            Label(issue.headline, systemImage: "exclamationmark.shield.fill").font(.headline).foregroundStyle(Theme.deny)
            Text(verbatim: issue.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("Until you decide, nothing you click here allows this connection. The alert denies it by itself after the countdown.").font(.caption)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel") { Task { await alerts.cancel(all: false) } }
                Button("Disable Identity Check…") { confirmDisableIdentity = true }.help(
                    Text("Stop checking this program's signature. Rules made here match by path only."))
                Button("Accept Modification") {}.disabled(true).help(Text("Needs the service to store a new code requirement. It does not offer that yet."))
                Spacer(minLength: 0)
                Button("Deny Any Connection", role: .destructive) { Task { await alerts.denyAnyConnection() } }.buttonStyle(.borderedProminent).tint(Theme.deny)
                    .help(Text("Makes an extra-high-priority deny rule for every connection of this program."))
            }
        }
    }
}

/// Corner badge shown when the alert is minimized.
struct MinimizedAlertBadge: View {
    @Environment(AlertCoordinator.self) private var alerts
    var body: some View {
        Button {
            alerts.queue.restore()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "bell.badge.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(Theme.ask, .primary)
                Text(verbatim: "\(alerts.queue.pending.count)").font(.headline.monospacedDigit())
            }.frame(width: 94, height: 78).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.3)))
        }.buttonStyle(.plain)
            .contextMenu {
                Button("Show Alert") { alerts.queue.restore() }
                Toggle("Keep Minimized", isOn: Binding(get: { alerts.queue.keepMinimized }, set: { alerts.queue.keepMinimized = $0 }))
            }
            .help(Text("\(alerts.queue.pending.count) pending connection(s). Click to open."))
            .accessibilityLabel(Text(verbatim: String(localized: "\(alerts.queue.pending.count) pending connection alerts")))
    }
}

/// Header shared by the alerts that are not about one connection: a tinted symbol tile and a title.
private struct AlertHeading: View {
    let symbol: String
    let tint: Color
    let title: String
    var caption: String?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40).background(
                tint.gradient, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 1) {
                if let caption { Text(verbatim: tr(caption)).font(.caption).foregroundStyle(.secondary) }
                Text(verbatim: title).font(.title3.bold()).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }
}

struct GeneralAlertCard: View {
    @Environment(AlertCoordinator.self) private var alerts
    let alert: GeneralAlert
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AlertHeading(symbol: "exclamationmark.triangle.fill", tint: Theme.ask, title: alert.title)
            Text(verbatim: alert.message).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack {
                Spacer()
                Button("OK") { alerts.queue.dismissGeneral(alert.id) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(18)
    }
}

/// Shown after connection and general alerts: a network the app does not know yet (spec section 5).
struct NewNetworkAlertCard: View {
    @Environment(ProfileController.self) private var profiles
    @Environment(RuleRepository.self) private var repository
    @State private var choice: String = "none"  // "none", "deactivate", or a profile ID
    @State private var newName = ""
    @State private var error: String?
    var body: some View {
        let context = profiles.networkQuestion
        VStack(alignment: .leading, spacing: 12) {
            AlertHeading(
                symbol: "wifi", tint: .blue, title: context?.wifiSSID.map { "“\($0)”" } ?? String(localized: "A network without a readable name"),
                caption: "Automatic Profile Switching")
            if context?.wifiSSID == nil { Banner(text: "The Wi-Fi name could not be read. Location Services must allow it.") }
            Text("A new network has been detected. Choose an action that shall be performed whenever this network is joined:").font(.callout).foregroundStyle(
                .secondary
            ).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 1) {
                row("none", "Do nothing")
                row("deactivate", "Deactivate the active profile")
                ForEach(repository.profiles, id: \.id) { row($0.id, String(localized: "Activate “\($0.name)”")) }
            }.padding(4).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            HStack {
                TextField("New profile name", text: $newName).textFieldStyle(.roundedBorder)
                Button("Create and Choose") {
                    do {
                        let p = try profiles.create(name: newName)
                        choice = p.id
                        newName = ""
                        error = nil
                    } catch { self.error = String(describing: error) }
                }.disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error {
                Label {
                    Text(verbatim: error)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                }.font(.caption).foregroundStyle(Theme.deny)
            }
            HStack {
                Spacer()
                Button("Decide Later") { profiles.decideLater() }.keyboardShortcut(.cancelAction)
                Button("Choose") {
                    do {
                        switch choice {
                        case "none": profiles.decideLater()
                        case "deactivate": try profiles.answerNetworkQuestion(profileID: nil, remember: false)
                        default: try profiles.answerNetworkQuestion(profileID: choice, remember: true)
                        }
                    } catch { self.error = String(describing: error) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(18)
    }
    private func row(_ id: String, _ title: String) -> some View {
        let selected = choice == id
        return Button {
            choice = id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(verbatim: tr(title)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }.padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

public struct AlertWindowView: View {
    @Environment(AlertCoordinator.self) private var alerts
    public var body: some View {
        Group {
            switch alerts.queue.nextKind {
            case .connection:
                if alerts.queue.isMinimized {
                    MinimizedAlertBadge()
                } else if let request = alerts.queue.current {
                    AlertCardView(request: request).id(request.id)
                }
            case .general: if let g = alerts.queue.currentGeneral { GeneralAlertCard(alert: g).id(g.id) }
            case .newNetwork: NewNetworkAlertCard()
            case nil:
                ContentUnavailableView("No pending connections", systemImage: "checkmark.shield", description: Text(verbatim: alerts.status)).padding(
                    .vertical, 20)
            }
        }.frame(width: alerts.queue.isMinimized && alerts.queue.nextKind == .connection ? 94 : 480).fixedSize(horizontal: false, vertical: true)
    }
}

/// The Connection Alerts section of the main window: the current alert, then the attempts waiting behind it.
struct AlertQueueView: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(ServiceConnection.self) private var service
    private var subtitle: String {
        let n = alerts.queue.pending.count
        return n == 0 ? tr("No pending connections") : "\(n) " + tr(n == 1 ? "pending connection" : "pending connections")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CategoryHeader(title: "Connection Alerts", subtitle: subtitle, symbol: "bell.badge", tint: Theme.ask)
                switch alerts.queue.nextKind {
                case .connection:
                    if let current = alerts.queue.current { alertBox { AlertCardView(request: current).id(current.id) } }
                case .general: if let g = alerts.queue.currentGeneral { alertBox { GeneralAlertCard(alert: g) } }
                case .newNetwork: alertBox { NewNetworkAlertCard() }
                case nil:
                    ContentUnavailableView(
                        "No pending connections", systemImage: "bell.slash",
                        description: Text(
                            service.authenticated
                                ? "The service returned no prompts for your user and session."
                                : "Connect the policy service, or evaluate a synthetic connection in Simulation to see an alert.")
                    ).frame(maxWidth: .infinity)
                }
                if alerts.cancellation.hasEnded { Button("Cancel All Attempts of Ended Processes") { Task { await alerts.cancelAllEnded() } } }
                if alerts.queue.queuedBehind > 0 {
                    ToolCard(title: "More Pending Connections") {
                        ForEach(alerts.queue.pending.dropFirst(), id: \.id) { r in
                            HStack(spacing: 8) {
                                Image(systemName: alerts.cancellation.isTerminated(r) ? "xmark.octagon.fill" : "clock").foregroundStyle(
                                    alerts.cancellation.isTerminated(r) ? Theme.deny : .secondary
                                ).accessibilityHidden(true)
                                Text(verbatim: r.processName).fontWeight(.semibold).lineLimit(1)
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                                Text(verbatim: "\(r.displayHost):\(r.remotePort.map(String.init) ?? "?")").foregroundStyle(.secondary).lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.font(.callout)
                        }
                    }.frame(maxWidth: 560)
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .topLeading)
        }.navigationTitle("Connection Alerts")
    }
    private func alertBox<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().frame(maxWidth: 560, alignment: .leading)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(Color.secondary.opacity(0.15)))
    }
}
