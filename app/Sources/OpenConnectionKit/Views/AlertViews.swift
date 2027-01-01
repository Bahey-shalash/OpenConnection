import SwiftUI
import PolicyCore
import PolicyWire

/// The question about a connection. Shown in its own window and on the Questions page, from top to bottom: the question, what is unusual about
/// it, Block and Allow, how long and for what the answer counts, the time left, and everything else behind "More About This Connection".
struct AlertCardView: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(QuickControls.self) private var controls
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(RuleRepository.self) private var repository
    let request: AlertRequest
    /// Only the question's own window can shrink to the badge.
    let isInWindow: Bool
    /// The tallest header seen while questions follow each other: a shorter one takes as much room, so that Block and Allow stay where they were.
    @Binding var headerRoom: CGFloat
    @State private var confirmCancelAll = false
    @State private var confirmDisableIdentity = false
    @FocusState private var noteFieldFocused: Bool
    private var terminated: Bool { alerts.cancellation.isTerminated(request) }
    private var siblings: Int { alerts.cancellation.siblings(of: request).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if alerts.identity.identityPanelVisible(request), let issue = request.signatureIssue { identityPanel(issue) } else { replyPanel }
            if let problem = alerts.problem { ProblemText(problem).id(alerts.answersFailed) }
            countdown
            DisclosureGroup("More About This Connection", isExpanded: detailsOpen.moving(.standard)) {
                AlertConnectionDetails(request: request, noteFieldFocused: $noteFieldFocused).padding(.top, Theme.Spacing.pt6)
            }.font(.callout).background { if alerts.queue.detailsOpen { closeDetails } }
        }
        .motion(.standard, value: alerts.countdown.remainingSeconds == nil).motion(.standard, value: alerts.problem)
        .motion(.standard, value: alerts.answersFailed).motion(.quick, value: alerts.isSettling).task(id: alerts.queue.shownAt) { await alerts.settle() }
        .padding(Theme.Spacing.pt18).background(AlertClickWatch { alerts.keyboard.take() })
        .motion(.quick, value: alerts.keyboard.answers)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in alerts.keyboard.leave() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: tr("Question about %@", request.processName)))
        .modifier(
            AlertConfirmations(
                request: request, siblings: siblings, confirmCancelAll: $confirmCancelAll, confirmDisableIdentity: $confirmDisableIdentity))
    }
    /// The question and what is unusual about it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            AlertQuestion(
                request: request, terminated: terminated, queuedBehind: alerts.queue.queuedBehind,
                spoken: alerts.sentence(for: request), isInWindow: isInWindow)
            // What is unusual about a connection belongs next to the question, not behind a tab.
            ForEach(AlertPresentation.warnings(for: request), id: \.self) { Banner(text: $0) }
        }
        // A height measured at another width (the first layout, a resized window) says nothing about this one.
        .onGeometryChange(for: CGSize.self, of: \.size) { old, new in headerRoom = old.width == new.width ? max(headerRoom, new.height) : new.height }
        .frame(minHeight: headerRoom, alignment: .top)
    }
    private var detailsOpen: Binding<Bool> { Binding(get: { alerts.queue.detailsOpen }, set: { alerts.queue.detailsOpen = $0 }) }
    /// Escape closes what is open before it answers anything.
    private var closeDetails: some View {
        Button("") { Motion.run(.standard) { alerts.queue.detailsOpen = false } }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
    }
    private var automaticAction: TimeoutAction {
        AlertPresentation.automaticAction(for: request, configured: settingsStore.settings.alert.timeoutAction)
    }

    @ViewBuilder private var countdown: some View {
        if let remaining = alerts.countdown.remainingSeconds, let total = alerts.countdown.totalSeconds {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: AlertPresentation.countdownText(automaticAction, seconds: remaining)).font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary).contentTransition(.numericText(countsDown: true))
                    Spacer()
                    Button("Take My Time") { alerts.countdown.cancel() }.buttonStyle(.link).font(.callout)
                        .help("Stops the countdown. If you do not answer at all, macOS gives up after a while and the connection is blocked.")
                }
                ProgressView(value: Double(total - remaining), total: Double(max(total, 1))).progressViewStyle(.linear).controlSize(.small)
                    .accessibilityHidden(true)  // the line above says it
            }
            .motion(.quick, value: remaining)
        } else if let notice = AlertPresentation.lateNotice(for: request) {
            // It comes while the person is about to click. Here it takes the place of the time that was left, and moves nothing they aim at.
            Banner(text: notice)
        }
    }

    // MARK: reply

    private var tokens: [AlertToken] {
        AlertPresentation.tokens(
            for: request, revealed: alerts.queue.moreScopes || settingsStore.settings.alert.alwaysShowPortDetails, chosen: alerts.queue.selectedTokenID)
    }
    /// The answer, then how long it lasts and what it covers.
    private var replyPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            answerButtons.keepsKeyboard(whileSending: alerts.busy)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    lifetimeRow
                    Divider()
                    scopeRows
                }
                .padding(Theme.Spacing.pt10).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
                // A click meant for the question before must not choose something here.
                .allowsHitTesting(!alerts.isSettling)
                otherButtons.background(shortcuts)
            }.disabled(alerts.busy)
        }
    }
    private var lifetimeRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Picker("How long the answer lasts", selection: Binding(get: { alerts.queue.choice.lifetime }, set: { alerts.queue.pick($0) })) {
                    ForEach(Array(alerts.queue.lifetimes(for: request).enumerated()), id: \.offset) { index, group in
                        if index > 0 { Divider() }
                        ForEach(group) { option in Text(option.appTitle).tag(option) }
                    }
                }.labelsHidden().fixedSize().help(Text("How long the answer lasts"))
                if repository.activeProfileID != nil {
                    Picker(
                        "Profile", selection: Binding(get: { alerts.queue.choice.onlyInActiveProfile }, set: { alerts.queue.choice.onlyInActiveProfile = $0 })
                    ) {
                        Text("In every profile").tag(false)
                        Text("Only in “\(controls.activeProfileName)”").tag(true)
                    }.labelsHidden().frame(maxWidth: 240, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            // The time moves on while the alert waits for its answer.
            TimelineView(.everyMinute) { _ in
                Text(verbatim: AlertPresentation.expiryText(alerts.queue.choice.lifetime, processName: request.processName, now: alerts.context.clock.now()))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, Theme.Spacing.pt6)
        }
    }
    private var scopeRows: some View {
        VStack(alignment: .leading, spacing: 1) {
            ChoiceRows(
                name: "What the answer counts for", rows: tokens.map { .init(id: $0.id, title: $0.title) }, picked: alerts.queue.selectedTokenID
            ) { id in
                guard let token = tokens.first(where: { $0.id == id }) else { return }
                Motion.run(.quick) { alerts.queue.select(token) }
            }.font(.callout)
            HStack(spacing: 8) {
                Button {
                    Motion.run(.standard) { alerts.queue.moreScopes.toggle() }
                } label: {
                    MorphingText(alerts.queue.moreScopes ? tr("Fewer Options") : tr("More Options"))
                }
                .buttonStyle(.link).motion(.word, value: alerts.queue.moreScopes).keyboardShortcut("d", modifiers: []).disabled(plainKeysBlocked)
                // The options that came are about ports and addresses.
                if alerts.queue.moreScopes { HelpButton(topic: .addressAndPort).transition(.opacity) }
            }
            .font(.callout).padding(.horizontal, Theme.Spacing.pt6).padding(.top, Theme.Spacing.pt3)
        }
    }
    /// Two buttons of one size: the alert asks, it does not recommend.
    private var answerButtons: some View {
        HStack(spacing: 10) {
            answerButton(.deny, title: "Block", symbol: "xmark", tint: Theme.denyFill)
            answerButton(.allow, title: "Allow", symbol: "checkmark", tint: Theme.allowFill)
        }.disabled(alerts.isSettling)
    }
    private func answerButton(_ action: Action, title: LocalizedStringKey, symbol: String, tint: Color) -> some View {
        Button {
            let press = AnswerPress.current()
            Task { await alerts.click(action, on: request, by: press) }
        } label: {
            Label(title, systemImage: symbol).font(.body.weight(.semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).padding(
                .vertical, Theme.Spacing.pt9
            ).background(tint, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9)).contentShape(RoundedRectangle(cornerRadius: Theme.Radius.pt9))
        }.overlay(alignment: .trailing) {
            // The keys count once the person has clicked into the question. The buttons say from when on.
            if alerts.keyboard.answers {
                Text(verbatim: AlertShortcut.keySign(for: action, confirmWithReturnAndEscape: strict)).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.trailing, Theme.Spacing.pt10).allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
            }
        }.buttonStyle(AnswerButtonStyle()).help(Text(verbatim: answerHelp(action)))
    }
    private var otherButtons: some View {
        HStack(spacing: 8) {
            if terminated {
                Button("Cancel") { if siblings > 0 { confirmCancelAll = true } else { Task { await alerts.cancel(all: false) } } }.help(
                    Text("The app has quit. Cancel this attempt."))
            } else {
                Button("Decide Later") { alerts.dismissCurrent() }.help(Text("Closes the question without an answer. The app asks again when it tries again."))
                Text("Blocked until then").foregroundStyle(.secondary)
            }
            Spacer()
            if isInWindow {
                Button {
                    Motion.run(.standard) { alerts.queue.minimize() }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }.help(Text("Minimize to a corner badge (⌘M)")).accessibilityLabel(Text("Minimize")).keyboardShortcut("m", modifiers: .command)
            }
        }.buttonStyle(.borderless).font(.callout).disabled(alerts.isSettling)
    }
    /// Keys without a modifier are typing while the notes field has focus.
    private var plainKeysBlocked: Bool {
        !AlertShortcutPolicy.isEnabled(hasModifier: false, textFieldFocused: noteFieldFocused || !alerts.keyboard.answers)
    }
    private var strict: Bool { settingsStore.settings.alert.confirmWithReturnAndEscape }
    /// "Allow (Return)": the tooltip of an answer button, naming the key from the shortcut table.
    private func answerHelp(_ action: Action) -> String {
        let key = AlertShortcut.keyName(for: action, confirmWithReturnAndEscape: strict && alerts.keyboard.answers) ?? ""
        return action == .allow ? tr("Allow (%@)", key) : tr("Block (%@)", key)
    }
    /// Invisible buttons carry the alert's keyboard shortcuts, one for each row of `AlertShortcut.all`. Answering by key is ignored for the
    /// first second, and a held answer key never answers (`AlertHeldKeyGuard`).
    private var shortcuts: some View {
        let strict = strict
        return HStack(spacing: 0) {
            ForEach(Array(AlertShortcut.all.enumerated()), id: \.offset) { _, shortcut in
                let chord = shortcut.chord(confirmWithReturnAndEscape: strict)
                key(shortcut, chord).disabled(
                    !shortcut.isEnabled(
                        confirmWithReturnAndEscape: strict, textFieldFocused: noteFieldFocused, keysAnswer: alerts.keyboard.answers)
                        || chord.key == .escape && alerts.queue.detailsOpen)
            }
            if strict {
                ForEach(Array(AlertShortcut.answers.enumerated()), id: \.offset) { _, shortcut in key(shortcut, shortcut.withoutReturnAndEscape) }
            }
        }.background(AlertHeldKeyGuard()).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }

    private func key(_ shortcut: AlertShortcut, _ chord: AlertChord) -> some View {
        Button("") {
            let press = AnswerPress.current()
            Task { await shortcut.perform(on: alerts, hasActiveProfile: repository.activeProfileID != nil, by: press) }
        }.keyboardShortcut(chord.keyboardShortcut)
    }

    // MARK: signature issue

    private func resolve(_ action: IdentityChangeAction) {
        let press = AnswerPress.current()
        Task { await alerts.resolveIdentity(action, by: press) }
    }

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
                    Text(
                        verbatim: subject.role == .helper
                            ? tr("Via %@", AppName.file(subject.path)) : AppName.file(subject.path)
                    ).font(.subheadline.bold())
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 2) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading)
                            Text("Before").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text("Now").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        GridRow {
                            Text("Signature").foregroundStyle(.secondary)
                            Text(verbatim: IdentityText.kind(subject.stored.signatureKind)).named(
                                tr("Before"), for: IdentityText.kind(subject.stored.signatureKind))
                            Text(verbatim: subject.current.map { IdentityText.kind($0.signatureKind) } ?? "-").named(
                                tr("Now"), for: subject.current.map { IdentityText.kind($0.signatureKind) } ?? "-")
                        }
                        GridRow {
                            Text("Developer team").foregroundStyle(.secondary)
                            Text(verbatim: subject.stored.teamIdentifier ?? "-").named(tr("Before"), for: subject.stored.teamIdentifier ?? "-")
                            NowValue(now: subject.current?.teamIdentifier, before: subject.stored.teamIdentifier)
                        }
                        GridRow {
                            Text("Identifier").foregroundStyle(.secondary)
                            IdentifierText(subject.stored.identifier ?? "-").named(tr("Before"), for: subject.stored.identifier ?? "-")
                            NowValue(now: subject.current?.identifier, before: subject.stored.identifier)
                        }
                        GridRow {
                            Text("Fingerprint").foregroundStyle(.secondary)
                            Text(value: IdentityText.hash(subject.stored.cdHash), of: "Before").font(.caption.monospaced())
                            Text(value: IdentityText.hash(subject.current?.cdHash), of: "Now").font(.caption.monospaced())
                        }
                    }.font(.callout)
                    ForEach(subject.issues, id: \.rawValue) {
                        Text(verbatim: "• " + IdentityText.issue($0)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .readsAs(IdentityText.issue($0))
                    }
                    if !subject.acceptable {
                        Text("This app cannot be accepted: it does not pass a signature check right now.").font(.caption).foregroundStyle(Theme.ask)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Nothing is allowed until you decide. When the countdown ends, the connection is blocked.").font(.callout)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ButtonLines {
                Button("Cancel") { alerts.dismissCurrent() }.help(Text("Closes the question without an answer. Nothing gets through."))
                    .modifier(EscapeCancels(isOff: noteFieldFocused || alerts.queue.detailsOpen || !alerts.keyboard.answers)).disabled(alerts.busy)
                Button("Stop Checking…") { confirmDisableIdentity = true }.help(Text("Stop checking this app's signature.")).disabled(alerts.busy)
                Button("It Is Fine") { resolve(.acceptModification) }.disabled(!change.subjects.allSatisfy(\.acceptable))
                    .help(Text("Remember the signature the app has now.")).keepsKeyboard(whileSending: alerts.busy)
                Button("Block This App", role: .destructive) { resolve(.denyAnyConnection) }.buttonStyle(.borderedProminent)
                    .tint(Theme.deny)
                    .help(Text("Makes a rule that blocks every connection of this app and comes before all others."))
                    .keepsKeyboard(whileSending: alerts.busy)
            }.disabled(alerts.isSettling)
        }
    }

    private func localPanel(_ issue: SignatureIssue) -> some View {
        ToolCard(tint: Theme.deny) {
            Label(issue.headline, systemImage: "exclamationmark.shield.fill").font(.headline).foregroundStyle(Theme.deny)
            Text(verbatim: issue.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("Nothing is allowed until you decide. When the countdown ends, the connection is blocked.").font(.callout)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel") { Task { await alerts.cancel(all: false) } }.modifier(
                    EscapeCancels(isOff: noteFieldFocused || alerts.queue.detailsOpen || !alerts.keyboard.answers))
                Button("Stop Checking…") { confirmDisableIdentity = true }.help(
                    Text("Stop checking this app's signature. Rules made here match by path only."))
                Spacer(minLength: 0)
                Button("Block This App", role: .destructive) { Task { await alerts.denyAnyConnection() } }.buttonStyle(.borderedProminent).tint(
                    Theme.deny
                )
                .help(Text("Makes a rule that blocks every connection of this app and comes before all others."))
            }.disabled(alerts.isSettling)
        }
    }
}

/// Escape presses this button, unless it was held since before the question, or leaves the notes field. Return does nothing here: nothing about a
/// changed app should be answered by habit.
private struct EscapeCancels: ViewModifier {
    let isOff: Bool
    func body(content: Content) -> some View { content.keyboardShortcut(isOff ? nil : .cancelAction).background(AlertHeldKeyGuard()) }
}

/// A team or an identifier. A single letter can be all that gives a copy away, so a long one takes more lines before anything of it is left out,
/// and breaks without a hyphen, which would read as a part of it.
private struct IdentifierText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(verbatim: text.map(String.init).joined(separator: "\u{200B}")).lineLimit(6).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
    }
}

/// What a signature says now. A value that is not the one from before says so in a word, not in its colour alone.
private struct NowValue: View {
    let now: String?
    let before: String?
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Text(verbatim: now ?? "-").lineLimit(1).fixedSize()
                change
            }
            VStack(alignment: .leading, spacing: 0) {
                IdentifierText(now ?? "-")
                change
            }
        }
        .foregroundStyle(now == before ? Color.primary : Theme.deny)
        .readsAs(tr("Now") + ", " + (now ?? "-") + (now == before ? "" : ", " + tr("changed")))
    }
    @ViewBuilder private var change: some View {
        if now != before {
            Label("changed", systemImage: "exclamationmark.triangle.fill").labelStyle(.titleAndIcon).font(.caption.weight(.medium)).fixedSize()
        }
    }
}

/// What the card asks before it cancels every attempt of an app that quit, or stops checking an app's signature.
private struct AlertConfirmations: ViewModifier {
    @Environment(AlertCoordinator.self) private var alerts
    let request: AlertRequest
    let siblings: Int
    @Binding var confirmCancelAll: Bool
    @Binding var confirmDisableIdentity: Bool

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Cancel all \(siblings + 1) attempts?", isPresented: $confirmCancelAll, titleVisibility: .visible) {
                Button("Cancel All", role: .destructive) { Task { await alerts.cancel(all: true) } }
                Button("Review Others") { Task { await alerts.cancel(all: false) } }
                Button("Keep Waiting", role: .cancel) {}
            } message: {
                Text(
                    """
                    \(siblings) more questions from \(request.processName) are waiting, but the app has quit. Cancel them all, or look at them one \
                    by one?
                    """
                )
            }
            .confirmationDialog("Turn off identity checks for \(request.processName)?", isPresented: $confirmDisableIdentity, titleVisibility: .visible) {
                Button("Turn Off Identity Checks", role: .destructive) {
                    let press = AnswerPress.current()
                    if alerts.identity.identityViaService(request) {
                        Task { await alerts.resolveIdentity(.disableIdentityCheck, by: press) }
                    } else {
                        alerts.disableIdentityCheck(by: press)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("A replaced or tampered copy of this app would no longer be noticed. Rules made here will match by path only.")
            }
    }
}

/// The answer buttons carry their colour themselves; pressed or switched off, they fade.
private struct AnswerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label.opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.75 : 1).scaleEffect(configuration.isPressed ? 0.98 : 1)
            .motion(.quick, value: configuration.isPressed)
    }
}

/// Corner badge shown when the alert is minimized.
struct MinimizedAlertBadge: View {
    @Environment(AlertCoordinator.self) private var alerts
    var body: some View {
        Button {
            Motion.run(.standard) { alerts.queue.restore() }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "bell.badge.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(Theme.ask, .primary)
                Text(verbatim: "\(alerts.queue.pending.count)").font(.headline.monospacedDigit()).contentTransition(.numericText())
                    .motion(.quick, value: alerts.queue.pending.count)
            }.frame(width: 94, height: 78).background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.pt14))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.pt14).strokeBorder(Color.secondary.opacity(0.3)))
        }.buttonStyle(.plain)
            .contextMenu {
                Button("Show Question") { alerts.queue.restore() }
                Toggle("Keep Minimized", isOn: Binding(get: { alerts.queue.keepMinimized }, set: { alerts.queue.keepMinimized = $0 }))
            }
            .help(Text(verbatim: AlertPresentation.pendingBadgeHelp(count: alerts.queue.pending.count)))
            .accessibilityLabel(Text(verbatim: AlertPresentation.pendingBadgeLabel(count: alerts.queue.pending.count)))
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
            Image(systemName: symbol).font(.system(size: Theme.FontSize.pt20, weight: .semibold)).foregroundStyle(.white).frame(width: 40, height: 40)
                .background(
                    tint.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9)
                ).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if let caption { Text(verbatim: tr(caption)).font(.caption).foregroundStyle(.secondary) }
                Text(verbatim: title).font(.title3.bold()).lineLimit(2).accessibilityAddTraits(.isHeader)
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
                .saidFirst(SpokenNews.sentences([alert.title, alert.message]))
            HStack {
                Spacer()
                Button("OK") { alerts.queue.dismissGeneral(alert.id) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(Theme.Spacing.pt18)
    }
}

/// Shown after connection and general alerts: a network the app does not know yet (spec section 5).
struct NewNetworkAlertCard: View {
    @Environment(ProfileController.self) private var profiles
    @Environment(NetworkFollower.self) private var network
    @Environment(RuleRepository.self) private var repository
    @Environment(ChangeHistory.self) private var history
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var choice: String = "none"  // "none", "deactivate", or a profile ID
    @State private var newName = ""
    @State private var error: String?
    var body: some View {
        let joined = network.question
        VStack(alignment: .leading, spacing: 12) {
            AlertHeading(
                symbol: SettingsText.networkSymbol(joined?.interfaceKind), tint: .blue, title: SettingsText.networkTitle(joined), caption: "A New Network")
            if joined?.ssid == nil, joined?.interfaceKind == .wifi {
                Banner(text: "macOS tells OpenConnection the name of a Wi-Fi network only if Location Services are on for it.", kind: .news)
            }
            Text(verbatim: network.questionText).fixedSize(horizontal: false, vertical: true)
                .saidFirst(network.sentence)
            ChoiceRows(
                name: "What happens on this network",
                rows: (["none", "deactivate"] + repository.shownProfiles.map(\.id)).map { .init(id: $0, title: title(of: $0)) }, picked: choice,
                rowPadding: Theme.Spacing.pt4, startsWithKeyboard: !voiceOver
            ) { id in Motion.run(.quick) { choice = id } }
            .padding(Theme.Spacing.pt4).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            HStack {
                TextField("New profile name", text: $newName).accessibilityLabel("New profile name").textFieldStyle(.roundedBorder).onSubmit(create)
                Button("Create and Choose", action: create).disabled(isNameEmpty)
            }
            if let error { ProblemText(error) }
            HStack {
                Spacer()
                Button("Decide Later") { network.decideLater() }.keyboardShortcut(.cancelAction)
                Button("Choose") {
                    do {
                        switch choice {
                        case "none": network.doNothing()
                        case "deactivate": try network.turnProfileOff()
                        default: try network.turnOn(profileID: choice)
                        }
                    } catch { self.error = errorText(error) }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.motion(.standard, value: error).padding(Theme.Spacing.pt18)
    }
    private var isNameEmpty: Bool { newName.trimmingCharacters(in: .whitespaces).isEmpty }
    private func create() {
        guard !isNameEmpty else { return }
        do {
            let p = try history.perform(tr("New Profile")) { try profiles.create(name: newName) }
            Motion.run(.lively) { choice = p.id }
            newName = ""
            error = nil
        } catch { self.error = errorText(error) }
    }
    private func title(of id: String) -> String {
        switch id {
        case "none": tr("Do Nothing")
        case "deactivate": tr("Turn the Profile Off")
        default: tr("Turn On “%@”", repository.profiles.first { $0.id == id }?.name ?? "")
        }
    }
}

public struct AlertWindowView: View {
    @Environment(AlertCoordinator.self) private var alerts
    @State private var headerRoom: CGFloat = 0
    public var body: some View {
        Group {
            switch alerts.queue.nextKind {
            case .connection:
                if alerts.queue.isMinimized {
                    MinimizedAlertBadge()
                } else if let request = alerts.queue.current {
                    VStack(spacing: 0) {
                        AlertCardView(request: request, isInWindow: true, headerRoom: $headerRoom).id(request.id)
                        // Below the question, so that Block and Allow do not move.
                        if alerts.receipt != nil || alerts.offersToStopAsking {
                            Divider()
                            VStack(alignment: .leading, spacing: 8) {
                                if let receipt = alerts.receipt { AlertReceiptLine(receipt: receipt) }
                                StopAsking()
                            }.padding(.horizontal, Theme.Spacing.pt18).padding(.vertical, Theme.Spacing.pt10)
                        }
                    }
                }
            case .general: if let g = alerts.queue.currentGeneral { GeneralAlertCard(alert: g).id(g.id) }
            case .newNetwork: NewNetworkAlertCard()
            case nil:
                if let receipt = alerts.parting {
                    // The last answer, for a moment: what the click did, and the way to change it.
                    AlertReceiptLine(receipt: receipt).padding(Theme.Spacing.pt18).onHover { alerts.holdsParting = $0 }
                } else {
                    ContentUnavailableView("No questions right now", systemImage: "checkmark.shield", description: Text(verbatim: alerts.status)).padding(
                        .vertical, Theme.Spacing.pt20)
                }
            }
        }
        .onChange(of: alerts.queue.current == nil) { _, none in if none { headerRoom = 0 } }
        .transition(.opacity).motion(.standard, value: alerts.queue.shownKey)
        .frame(width: alerts.queue.isMinimized && alerts.queue.nextKind == .connection ? 94 : AlertWindowPlacement.questionWidth).fixedSize(
            horizontal: false, vertical: true
        )
        .navigationTitle(alerts.queue.nextKind == .newNetwork || alerts.queue.nextKind == .general ? tr("Questions") : tr("Connection Alert"))
    }
}

/// The Connection Alerts section of the main window: the current alert, then the attempts waiting behind it.
struct AlertQueueView: View {
    @Environment(AlertCoordinator.self) private var alerts
    @Environment(Navigator.self) private var navigator
    @State private var headerRoom: CGFloat = 0
    private var subtitle: String {
        AlertPresentation.pendingSubtitle(count: alerts.queue.pending.count)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                front
                if alerts.cancellation.hasEnded { Button("Cancel All Questions of Apps That Quit") { Task { await alerts.cancelAllEnded() } } }
                StopAsking()
                if alerts.queue.queuedBehind > 0 { NextQuestions() }
            }
            .motion(.standard, value: alerts.queue.shownKey).motion(.standard, value: alerts.queue.pending.map(\.id))
            .padding(Theme.Spacing.pt24).frame(maxWidth: Theme.Width.question).frame(maxWidth: .infinity)
        }.alive().navigationTitle("Questions").navigationSubtitle(subtitle)
            .onChange(of: alerts.queue.current == nil) { _, none in if none { headerRoom = 0 } }
    }
    /// What the alert window would show now.
    @ViewBuilder private var front: some View {
        switch alerts.queue.nextKind {
        case .connection:
            if let current = alerts.queue.current {
                alertBox { AlertCardView(request: current, isInWindow: false, headerRoom: $headerRoom).id(current.id) }
                receiptLine
            }
        case .general: if let g = alerts.queue.currentGeneral { alertBox { GeneralAlertCard(alert: g).id(g.id) } }
        case .newNetwork: alertBox { NewNetworkAlertCard() }
        case nil:
            noQuestions
            receiptLine
        }
    }
    /// The sidebar has no row for this page now, so the page itself leads on: Return and Escape go Home.
    private var noQuestions: some View {
        ContentUnavailableView {
            if alerts.receipt == nil {
                Label("No questions right now", systemImage: "checkmark.bubble")
            } else {
                Label("No questions left", systemImage: "checkmark.bubble")
            }
        } description: {
            Text("When an app wants to connect and no rule covers it, the question appears here.")
        } actions: {
            Button("Go to Home", action: goHome).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        // A button has one shortcut, so Escape has a button of its own that is not seen.
        .background { Button("", action: goHome).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
    private func goHome() { navigator.open(.home) }
    @ViewBuilder private var receiptLine: some View {
        if let receipt = alerts.receipt { AlertReceiptLine(receipt: receipt).padding(.horizontal, Theme.Spacing.pt18).transition(.card) }
    }
    private func alertBox<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content().frame(maxWidth: .infinity, alignment: .leading).transition(.card)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardCorner).strokeBorder(Color.secondary.opacity(0.15)))
    }
}

/// The questions behind the one in front. A click brings one forward.
private struct NextQuestions: View {
    @Environment(AlertCoordinator.self) private var alerts

    var body: some View {
        ToolCard(title: "Next Questions") {
            ForEach(alerts.queue.pending.dropFirst(), id: \.id) { r in
                Button {
                    Motion.run(.lively) { alerts.bringForward(r.id) }
                } label: {
                    HStack {
                        AppAndPlace(path: r.processPath, place: r.displayHost)
                        Spacer(minLength: 0)
                        if alerts.cancellation.isTerminated(r) { Text("This app has quit.").font(.callout).foregroundStyle(Theme.deny) }
                    }.contentShape(Rectangle())
                }.buttonStyle(PressableRow()).help("Answer this one first").transition(.card)
            }
        }
    }
}
